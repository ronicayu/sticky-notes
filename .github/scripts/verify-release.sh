#!/usr/bin/env bash
set -euo pipefail

# Check the notarized DMG the way a user's Mac will: ticket, Gatekeeper
# verdict, signing team and hardened runtime of every executable piece, and the
# update keys in Info.plist.
# Usage: verify-release.sh <dmg>
# Requires: APPLE_TEAM_ID
# Optional: SPARKLE_PUBLIC_KEY (when set, the app must carry the update feed
#           and exactly this key)

dmg="${1-}"
if [[ -z "$dmg" || ! -f "$dmg" ]]; then printf 'Usage: verify-release.sh <path-to-dmg>\n' >&2; exit 1; fi
if [[ -z "${APPLE_TEAM_ID:-}" ]]; then printf 'Missing APPLE_TEAM_ID\n' >&2; exit 1; fi

fail() { printf 'verify-release: %s\n' "$*" >&2; exit 1; }

echo "-> Stapled ticket"
xcrun stapler validate "$dmg"

mount=$(mktemp -d)
detach() { hdiutil detach "$mount" -quiet >/dev/null 2>&1 || hdiutil detach "$mount" -force -quiet >/dev/null 2>&1 || true; rmdir "$mount" 2>/dev/null || true; }
trap detach EXIT
hdiutil attach "$dmg" -mountpoint "$mount" -nobrowse -readonly -noautoopen -quiet

app="$mount/StickyNotes.app"
[[ -d "$app" ]] || fail "StickyNotes.app is not in the disk image"

echo "-> Gatekeeper"
assessment=$(spctl -a -vv -t exec "$app" 2>&1) || fail "spctl rejected the app: $assessment"
printf '%s\n' "$assessment"
grep -q 'source=Notarized Developer ID' <<<"$assessment" || fail "the app is not accepted as Notarized Developer ID"

echo "-> Signing team and hardened runtime"
framework="$app/Contents/Frameworks/Sparkle.framework"
sparkle_b="$framework/Versions/B"
for target in "$app" "$framework" "$sparkle_b/Autoupdate" "$sparkle_b/Updater.app" \
              "$sparkle_b/XPCServices/Installer.xpc" "$sparkle_b/XPCServices/Downloader.xpc"; do
  [[ -e "$target" ]] || fail "missing $target"
  details=$(codesign -dv --verbose=4 "$target" 2>&1) || fail "codesign cannot read $target: $details"
  grep -q "^TeamIdentifier=$APPLE_TEAM_ID\$" <<<"$details" || fail "$target is not signed by team $APPLE_TEAM_ID"
  grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime' <<<"$details" || fail "$target lacks the hardened runtime"
  echo "   ok ${target#"$mount"/}"
done

echo "-> Package resource bundles"
# KeyboardShortcuts' Bundle.module stops the app (Settings, shortcut recorders)
# when its bundle is not in Contents/Resources.
ks="$app/Contents/Resources/KeyboardShortcuts_KeyboardShortcuts.bundle"
[[ -d "$ks" ]] || fail "KeyboardShortcuts_KeyboardShortcuts.bundle is missing from Contents/Resources"
find "$ks" -type d -name en.lproj | grep -q . || fail "KeyboardShortcuts_KeyboardShortcuts.bundle has no en.lproj"
find "$ks" -maxdepth 1 | sed "s#^$app/##"
# The lookup code differs between toolchains, so run it in the shipped app.
"$(dirname "${BASH_SOURCE[0]}")/check-resources.sh" "$app" || fail "the app cannot load its package resources"

echo "-> Signature of the whole bundle"
codesign --verify --deep --strict --verbose=2 "$app"

if [[ -n "${SPARKLE_PUBLIC_KEY:-}" ]]; then
  echo "-> Update keys"
  plist="$app/Contents/Info.plist"
  feed=$(plutil -extract SUFeedURL raw "$plist" 2>/dev/null) || fail "SUFeedURL is missing from Info.plist"
  [[ -n "$feed" ]] || fail "SUFeedURL is empty"
  key=$(plutil -extract SUPublicEDKey raw "$plist" 2>/dev/null) || fail "SUPublicEDKey is missing from Info.plist"
  [[ "$key" == "$SPARKLE_PUBLIC_KEY" ]] || fail "SUPublicEDKey does not match SPARKLE_PUBLIC_KEY"
  echo "   feed $feed"
fi

echo "-> Verified: $dmg"
