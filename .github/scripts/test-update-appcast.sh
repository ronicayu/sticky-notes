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
  echo "A beta version entered the feed without the beta channel" >&2; exit 1
fi
if python3 "$script" "$feed" 1.1.0 11 "$work/a.dmg" sigA "$url" beta 2>/dev/null; then
  echo "A plain version entered the feed on the beta channel" >&2; exit 1
fi
if python3 "$script" "$feed" 1.1.0-beta.1 abc "$work/a.dmg" sigA "$url" beta 2>/dev/null; then
  echo "A non-numeric build number entered the beta channel" >&2; exit 1
fi
if python3 "$script" "$feed" 1.1.0-beta.1 11 "$work/a.dmg" sigA "$url" nightly 2>/dev/null; then
  echo "An unknown channel entered the feed" >&2; exit 1
fi
if python3 "$script" "$feed" 1.1.0 abc "$work/a.dmg" sigA "$url" 2>/dev/null; then
  echo "A non-numeric build number entered the feed" >&2; exit 1
fi

python3 "$script" "$feed" 1.1.0 25 "$work/b.dmg" sigB "$url"
if python3 "$script" "$feed" 1.2.0 20 "$work/b.dmg" sigC "$url" 2>/dev/null; then
  echo "A lower build number entered the feed" >&2; exit 1
fi
beta_url="https://example.com/StickyNotes-beta.dmg"
python3 "$script" "$feed" 1.2.0-beta.1 30 "$work/b.dmg" sigC "$beta_url" beta
python3 "$script" "$feed" 1.2.0-beta.1 30 "$work/b.dmg" sigC "$beta_url" beta
if python3 "$script" "$feed" 1.2.0-beta.1 30 "$work/a.dmg" sigC "$beta_url" beta 2>/dev/null; then
  echo "A published beta was replaced with different bytes" >&2; exit 1
fi
if python3 "$script" "$feed" 1.2.0-beta.0 29 "$work/b.dmg" sigD "$beta_url" beta 2>/dev/null; then
  echo "A lower beta build entered the beta channel" >&2; exit 1
fi
# A maintenance release below the newest beta is still offered to everyone.
python3 "$script" "$feed" 1.1.1 26 "$work/b.dmg" sigE "$url"

python3 - "$feed" <<'PY'
import sys
import xml.etree.ElementTree as ET

ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
items = ET.parse(sys.argv[1]).getroot().find("channel").findall("item")
found = [(i.find("enclosure").get(ns + "version"), i.find("enclosure").get(ns + "shortVersionString"),
          i.findtext(ns + "channel")) for i in items]
assert found == [("30", "1.2.0-beta.1", "beta"), ("26", "1.1.1", None), ("25", "1.1.0", None), ("10", "1.0.0", None)], found
beta = items[0]
assert beta.find("enclosure").get("url") == "https://example.com/StickyNotes-beta.dmg"
assert beta.find("enclosure").get(ns + "edSignature") == "sigC"
assert all(i.find(ns + "channel") is None for i in items[1:])
PY
echo "update-appcast.py: ok"
