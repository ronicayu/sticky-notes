#!/usr/bin/env bash
set -euo pipefail

# Set up the temporary signing keychain, then build and sign the app and
# package it into build/StickyNotes-<VERSION>.dmg.
# Usage: sign-macos.sh   (run from anywhere; reads VERSION from the env)
# Requires: APPLE_CERTIFICATE, APPLE_CERTIFICATE_PASSWORD,
#           APPLE_SIGNING_IDENTITY, APPLE_TEAM_ID, VERSION, RUNNER_TEMP
# Optional: SPARKLE_PUBLIC_KEY (without it the app has no update feed)

if [[ "${GITHUB_ACTIONS:-}" != true ]]; then
  printf 'Run this release script through GitHub Actions on a trusted macOS runner.\n' >&2
  exit 1
fi
for name in APPLE_CERTIFICATE APPLE_CERTIFICATE_PASSWORD APPLE_SIGNING_IDENTITY APPLE_TEAM_ID VERSION RUNNER_TEMP; do
  if [[ -z "${!name:-}" ]]; then printf 'Missing required secret/environment variable: %s\n' "$name" >&2; exit 1; fi
done

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=signing-keychain.sh
source "$script_dir/signing-keychain.sh"
setup_signing_keychain

cd "$script_dir/../.."
SIGN_IDENTITY="$APPLE_SIGNING_IDENTITY" ./scripts/build-app.sh
./scripts/make-dmg.sh "$VERSION"
