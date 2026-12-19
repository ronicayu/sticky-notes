#!/usr/bin/env bash
# Fetch the pinned Sparkle SDK (sign_update lives in it) and print its folder.
set -euo pipefail
VERSION=2.11.0
SHA256=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
dir="${1:-${RUNNER_TEMP:-/tmp}/sparkle-sdk}"
mkdir -p "$dir"
archive="$dir/Sparkle-$VERSION.tar.xz"
curl -fsSL --retry 3 -o "$archive" \
    "https://github.com/sparkle-project/Sparkle/releases/download/$VERSION/Sparkle-$VERSION.tar.xz"
echo "$SHA256  $archive" | shasum -a 256 -c - >&2
tar -xJf "$archive" -C "$dir" bin
echo "$dir"
