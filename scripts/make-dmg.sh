#!/usr/bin/env bash
set -euo pipefail

# Package build/StickyNotes.app into a drag-to-Applications disk image.
# Usage: scripts/make-dmg.sh <version>      (version without the leading "v")
# Output: build/StickyNotes-<version>.dmg

if [ "$#" -ne 1 ]; then
    echo "Usage: $0 <version>" >&2
    exit 1
fi
VERSION="$1"
# The version ends up in a file name.
if [[ ! "${VERSION}" =~ ^[0-9A-Za-z][0-9A-Za-z._+-]*$ ]]; then
    echo "error: invalid version '${VERSION}'" >&2
    exit 1
fi

cd "$(dirname "$0")/.."

APP_NAME="StickyNotes"
APP_DIR="build/${APP_NAME}.app"
DMG="build/${APP_NAME}-${VERSION}.dmg"
STAGING="build/dmg-staging"

if [ ! -d "${APP_DIR}" ]; then
    echo "error: ${APP_DIR} not found; run scripts/build-app.sh first" >&2
    exit 1
fi

rm -rf "${STAGING}"
mkdir -p "${STAGING}"
ditto "${APP_DIR}" "${STAGING}/${APP_NAME}.app"
ln -s /Applications "${STAGING}/Applications"

rm -f "${DMG}"
hdiutil create -volname "${APP_NAME}" -srcfolder "${STAGING}" -ov -format UDZO "${DMG}" >/dev/null
rm -rf "${STAGING}"

echo "==> ${DMG} ($(du -h "${DMG}" | cut -f1))"
