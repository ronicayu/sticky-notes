#!/usr/bin/env python3
"""Add one release to the Sparkle feed, newest build first.

usage: update-appcast.py FEED VERSION BUILD DMG EDSIGNATURE URL
VERSION is the plain X.Y.Z release version; BUILD is the app's CFBundleVersion,
the number Sparkle compares. Creates the feed when it does not exist. Refuses
to change an item that is already published with different bytes, and refuses
a new item whose build number is not above every published one: Sparkle
offers only a higher build.
"""
import datetime
import email.utils
import pathlib
import re
import sys
import xml.etree.ElementTree as ET

SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SPARKLE)
S = f"{{{SPARKLE}}}"

feed, version, build, dmg, signature, url = sys.argv[1:]
feed, dmg = pathlib.Path(feed), pathlib.Path(dmg)
if not re.fullmatch(r"\d+\.\d+\.\d+", version):
    raise SystemExit(f"Only plain X.Y.Z versions go in the feed, got {version}")
if not re.fullmatch(r"\d+", build):
    raise SystemExit(f"The build number must be an integer, got {build}")

if feed.exists():
    root = ET.fromstring(feed.read_bytes())
    channel = root.find("channel")
else:
    root = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(root, "channel")
    ET.SubElement(channel, "title").text = "Sticky Notes Updates"
    ET.SubElement(channel, "link").text = "https://github.com/ronicayu/ronicayu.github.io/releases"
    ET.SubElement(channel, "description").text = "Signed Sticky Notes updates."
    ET.SubElement(channel, "language").text = "en"

items, prior_date = [], None
for item in channel.findall("item"):
    enclosure = item.find("enclosure")
    if enclosure.get(f"{S}shortVersionString") == version:
        if enclosure.get(f"{S}edSignature") != signature or enclosure.get("length") != str(dmg.stat().st_size):
            raise SystemExit("Refusing to replace a published update with different bytes")
        prior_date = item.findtext("pubDate")
    else:
        items.append((int(enclosure.get(f"{S}version")), item))
    channel.remove(item)

item = ET.Element("item")
ET.SubElement(item, "title").text = f"Sticky Notes {version}"
ET.SubElement(item, "pubDate").text = prior_date or email.utils.format_datetime(
    datetime.datetime.now(datetime.timezone.utc))
ET.SubElement(item, f"{S}minimumSystemVersion").text = "13.0"
ET.SubElement(item, "enclosure", {
    "url": url, "length": str(dmg.stat().st_size), "type": "application/x-apple-diskimage",
    f"{S}version": build, f"{S}shortVersionString": version, f"{S}edSignature": signature})
if prior_date is None and items and int(build) <= max(b for b, _ in items):
    raise SystemExit(f"Build {build} is not above the newest published build")
items.append((int(build), item))
for _, it in sorted(items, key=lambda e: e[0], reverse=True)[:30]:
    channel.append(it)
ET.indent(root, space="  ")
feed.write_bytes(ET.tostring(root, encoding="utf-8", xml_declaration=True))
