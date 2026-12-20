#!/usr/bin/env bash
set -euo pipefail

# Exercises update-appcast.py against a temporary feed and dummy files.
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
script="$here/update-appcast.py"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
feed="$work/appcast.xml"
url="https://example.com/StickyNotes.dmg"

printf 'first' > "$work/a.dmg"
printf 'second build' > "$work/b.dmg"

python3 "$script" "$feed" 1.0.0 10 "$work/a.dmg" sigA "$url"
python3 "$script" "$feed" 1.0.0 10 "$work/a.dmg" sigA "$url"

if python3 "$script" "$feed" 1.0.0 10 "$work/b.dmg" sigA "$url" 2>/dev/null; then
  echo "A published item was replaced with different bytes" >&2; exit 1
fi
if python3 "$script" "$feed" 1.0.0 10 "$work/a.dmg" sigB "$url" 2>/dev/null; then
  echo "A published item was replaced with a different signature" >&2; exit 1
fi
if python3 "$script" "$feed" 1.1.0-beta.1 11 "$work/a.dmg" sigA "$url" 2>/dev/null; then
  echo "A pre-release version entered the feed" >&2; exit 1
fi
if python3 "$script" "$feed" 1.1.0 abc "$work/a.dmg" sigA "$url" 2>/dev/null; then
  echo "A non-numeric build number entered the feed" >&2; exit 1
fi

python3 "$script" "$feed" 1.1.0 25 "$work/b.dmg" sigB "$url"
if python3 "$script" "$feed" 1.2.0 20 "$work/b.dmg" sigC "$url" 2>/dev/null; then
  echo "A lower build number entered the feed" >&2; exit 1
fi

python3 - "$feed" <<'PY'
import sys
import xml.etree.ElementTree as ET

ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
items = ET.parse(sys.argv[1]).getroot().find("channel").findall("item")
found = [(i.find("enclosure").get(ns + "version"), i.find("enclosure").get(ns + "shortVersionString")) for i in items]
assert found == [("25", "1.1.0"), ("10", "1.0.0")], found
PY
echo "update-appcast.py: ok"
