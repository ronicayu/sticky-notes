#!/usr/bin/env bash
# Run the app's --check-resources with this checkout's .build hidden. Some
# toolchains' Bundle.module falls back to the absolute .build path of the
# machine that compiled the app, which exists only here, not on a user's Mac.
#
# usage: check-resources.sh APP
set -euo pipefail
app=$1
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
if [[ -d "$root/.build" ]]; then
  mv "$root/.build" "$root/.build.hidden"
  trap 'mv "$root/.build.hidden" "$root/.build"' EXIT
fi
"$app/Contents/MacOS/StickyNotes" --check-resources
