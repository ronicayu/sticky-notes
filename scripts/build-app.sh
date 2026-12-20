#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIG="release"
APP_NAME="StickyNotes"
APP_DIR="build/${APP_NAME}.app"
EXEC_NAME="StickyNotes"

echo "==> swift build -c ${CONFIG}"
swift build -c "${CONFIG}"

BIN_PATH="$(swift build -c "${CONFIG}" --show-bin-path)/${EXEC_NAME}"
if [ ! -x "${BIN_PATH}" ]; then
    echo "Build artifact not found at ${BIN_PATH}" >&2
    exit 1
fi

echo "==> assembling ${APP_DIR}"
rm -rf "${APP_DIR}"
mkdir -p "${APP_DIR}/Contents/MacOS"
mkdir -p "${APP_DIR}/Contents/Resources"

cp "${BIN_PATH}" "${APP_DIR}/Contents/MacOS/${EXEC_NAME}"
# Packages with resources (KeyboardShortcuts) find them through Bundle.module,
# which looks in Contents/Resources and stops the app when the bundle is absent.
for bundle in "$(dirname "${BIN_PATH}")"/*.bundle; do
    [ -d "${bundle}" ] && ditto "${bundle}" "${APP_DIR}/Contents/Resources/$(basename "${bundle}")"
done
cp Resources/Info.plist "${APP_DIR}/Contents/Info.plist"

# Substitute the version placeholder in the copied Info.plist. Pass VERSION
# explicitly (CI does this) or fall back to the latest git tag.
# `|| true` matters: with `set -euo pipefail`, a repo with no tags — a fresh
# clone, or a CI checkout that didn't fetch them — makes `git describe` exit
# 128 and takes the whole script down before the bundle is assembled.
APP_VERSION="${VERSION:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)}"
APP_VERSION="${APP_VERSION:-0.0.0-dev}"
sed -i '' "s|__APP_VERSION__|${APP_VERSION}|g" "${APP_DIR}/Contents/Info.plist"

# CFBundleVersion is the build number updaters compare, so it has to grow with
# every commit: the commit count. Override with BUILD_NUMBER, as with VERSION.
# It must stay numeric, so a missing git history stamps 0 rather than text.
# A shallow clone counts only the commits it fetched, which would look like a
# downgrade to an updater, so say so.
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || true)}"
BUILD_NUMBER="${BUILD_NUMBER:-0}"
case "${BUILD_NUMBER}" in
    ''|*[!0-9]*) echo "BUILD_NUMBER must be a number, got '${BUILD_NUMBER}'" >&2; exit 1 ;;
esac
if [ "$(git rev-parse --is-shallow-repository 2>/dev/null || echo false)" = "true" ]; then
    echo "warning: shallow clone; build number ${BUILD_NUMBER} undercounts the history" >&2
fi
sed -i '' "s|__BUILD_NUMBER__|${BUILD_NUMBER}|g" "${APP_DIR}/Contents/Info.plist"
echo "==> version ${APP_VERSION}, build ${BUILD_NUMBER}"

# Generate icons on demand if missing.
if [ ! -f Resources/AppIcon.icns ]; then
    ./scripts/generate-icon.sh
fi

cp Resources/AppIcon.icns "${APP_DIR}/Contents/Resources/AppIcon.icns"
cp Resources/MenuBarIcon.png "${APP_DIR}/Contents/Resources/MenuBarIcon.png"
cp Resources/MenuBarIcon@2x.png "${APP_DIR}/Contents/Resources/MenuBarIcon@2x.png"

# Updates: Sparkle only starts when the plist names a feed and its public key.
if [ -n "${SPARKLE_PUBLIC_KEY:-}" ]; then
    PLIST="${APP_DIR}/Contents/Info.plist"
    plutil -insert SUFeedURL -string "${SPARKLE_FEED_URL:-https://ronicayu.github.io/updates/sticky-notes/appcast.xml}" "${PLIST}"
    plutil -insert SUPublicEDKey -string "${SPARKLE_PUBLIC_KEY}" "${PLIST}"
    plutil -insert SURequireSignedFeed -bool true "${PLIST}"
    plutil -insert SUVerifyUpdateBeforeExtraction -bool true "${PLIST}"
    plutil -insert SUAllowsAutomaticUpdates -bool false "${PLIST}"
    plutil -insert SUSendProfileInfo -bool false "${PLIST}"
fi

# Sparkle.framework comes from the package's binary artifact.
SPARKLE_FRAMEWORK="$(find .build/artifacts/sparkle -type d -name Sparkle.framework -path '*macos-arm64_x86_64*' | head -1)"
if [ -z "${SPARKLE_FRAMEWORK}" ]; then
    echo "error: Sparkle.framework not found; run 'swift package resolve'" >&2
    exit 1
fi
mkdir -p "${APP_DIR}/Contents/Frameworks"
ditto "${SPARKLE_FRAMEWORK}" "${APP_DIR}/Contents/Frameworks/Sparkle.framework"

# Signing, inside out and without --deep. A "Developer ID Application:"
# identity in SIGN_IDENTITY gives the hardened runtime and a secure timestamp,
# which notarization requires; anything else is signed ad hoc. Notarization
# runs only in CI (.github/workflows/release.yml).
#
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
sign() {
    if [[ "${SIGN_IDENTITY}" == "Developer ID Application:"* ]]; then
        codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" "$@"
    else
        codesign --force --sign - "$@"
    fi
}
# Sparkle's nested code keeps its own entitlements (Downloader.xpc has some).
sign_nested() {
    local target="$1"
    if [[ "${SIGN_IDENTITY}" == "Developer ID Application:"* ]]; then
        codesign --force --options runtime --timestamp --preserve-metadata=entitlements \
                 --sign "${SIGN_IDENTITY}" "${target}"
    else
        codesign --force --sign - "${target}"
    fi
}

if [[ "${SIGN_IDENTITY}" == "Developer ID Application:"* ]]; then
    echo "==> signing with ${SIGN_IDENTITY}"
else
    echo "==> ad-hoc signing (set SIGN_IDENTITY for a distributable build)"
fi
# Sparkle's documented order: XPC services, Autoupdate, Updater.app, framework.
SPARKLE_B="${APP_DIR}/Contents/Frameworks/Sparkle.framework/Versions/B"
for nested in "${SPARKLE_B}/XPCServices/Installer.xpc" "${SPARKLE_B}/XPCServices/Downloader.xpc" \
              "${SPARKLE_B}/Autoupdate" "${SPARKLE_B}/Updater.app" \
              "${APP_DIR}/Contents/Frameworks/Sparkle.framework"; do
    sign_nested "${nested}"
done
for bundle in "${APP_DIR}"/Contents/Resources/*.bundle; do
    [ -d "${bundle}" ] && sign "${bundle}"
done
sign "${APP_DIR}"

# The signature must survive the assembly intact.
codesign --verify --deep --strict --verbose=2 "${APP_DIR}"

echo "==> done: ${APP_DIR}"
echo
echo "Run with: open ${APP_DIR}"
echo "Install:  cp -R ${APP_DIR} /Applications/"
