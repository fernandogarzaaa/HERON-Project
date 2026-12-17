#!/usr/bin/env python3
"""Writes Heron's Sparkle appcast with a new release at the top (docs/designs/sparkle-updater.md).

    python3 packaging/macos/sparkle-appcast.py --existing OLD.xml --out appcast.xml \\
        --version 0.3.5 --url https://.../Heron-macos-universal.zip --length 123 \\
        --signature BASE64 --changelog CHANGELOG.md --link https://.../releases/tag/v0.3.5

The release workflow runs it in the publish job. --existing may name a missing file (the first release
with Sparkle). An item with the same version is replaced; the newest --keep items are kept. Release
notes are the version's CHANGELOG section, embedded as markdown (Sparkle 2.9+).
Only the standard library, so it runs on any runner.
"""
from __future__ import annotations

import argparse
import email.utils
import os
import re
import sys
import xml.etree.ElementTree as ET

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
DC_NS = "http://purl.org/dc/elements/1.1/"
ET.register_namespace("sparkle", SPARKLE_NS)
ET.register_namespace("dc", DC_NS)


def sp(tag: str) -> str:
    return f"{{{SPARKLE_NS}}}{tag}"


def changelog_section(path: str, version: str) -> str:
    """The body of `## <version> ...` in CHANGELOG.md, without its heading; empty if there is none."""
    with open(path, encoding="utf-8") as f:
        lines = f.read().splitlines()
    out: list[str] = []
    showing = False
    for line in lines:
        if line.startswith("## "):
            if showing:
                break
            showing = line.startswith(f"## {version} ") or line.strip() == f"## {version}"
            continue
        if showing:
            out.append(line)
    return "\n".join(out).strip()


def new_feed(title: str, link: str) -> ET.ElementTree:
    rss = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = title
    ET.SubElement(channel, "link").text = link
    ET.SubElement(channel, "description").text = f"Updates for {title}"
    ET.SubElement(channel, "language").text = "en"
    return ET.ElementTree(rss)


def item_version(item: ET.Element) -> str | None:
    v = item.find(sp("version"))
    if v is not None and v.text:
        return v.text.strip()
    enc = item.find("enclosure")
    if enc is not None:
        return enc.get(sp("version"))
    return None


def build(args: argparse.Namespace) -> ET.ElementTree:
    if not re.fullmatch(r"[A-Za-z0-9+/]{86}==", args.signature):
        raise SystemExit(f"--signature is not a base64 ed25519 signature: {args.signature!r}")
    if not args.url.startswith("https://"):
        raise SystemExit("--url must be https (App Transport Security)")

    if args.existing and os.path.exists(args.existing) and os.path.getsize(args.existing) > 0:
        tree = ET.parse(args.existing)
    else:
        tree = new_feed(args.title, args.feed_link)
    channel = tree.getroot().find("channel")
    if channel is None:
        raise SystemExit(f"{args.existing} has no <channel>")

    for old in list(channel.findall("item")):
        if item_version(old) == args.version:
            channel.remove(old)

    item = ET.Element("item")
    ET.SubElement(item, "title").text = f"{args.title} {args.version}"
    if args.link:
        ET.SubElement(item, "link").text = args.link
    ET.SubElement(item, sp("version")).text = args.version
    ET.SubElement(item, sp("shortVersionString")).text = args.version
    ET.SubElement(item, sp("minimumSystemVersion")).text = args.minimum_system_version
    ET.SubElement(item, "pubDate").text = args.pub_date or email.utils.formatdate(usegmt=True)
    notes = changelog_section(args.changelog, args.version) if args.changelog else ""
    if notes:
        desc = ET.SubElement(item, "description", {sp("format"): "markdown"})
        desc.text = notes
    ET.SubElement(
        item,
        "enclosure",
        {
            "url": args.url,
            "length": str(args.length),
            "type": "application/octet-stream",
            sp("edSignature"): args.signature,
        },
    )

    # New item goes before the existing items, after the channel's own elements.
    items = channel.findall("item")
    index = list(channel).index(items[0]) if items else len(list(channel))
    channel.insert(index, item)
    for extra in channel.findall("item")[args.keep:]:
        channel.remove(extra)
    ET.indent(tree, space="  ")
    return tree


def main(argv: list[str]) -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--existing", help="the current appcast.xml; may be missing")
    p.add_argument("--out", required=True)
    p.add_argument("--version", required=True, help="CFBundleVersion of the new app")
    p.add_argument("--url", required=True, help="https URL of the signed update archive")
    p.add_argument("--length", required=True, type=int, help="archive size in bytes")
    p.add_argument("--signature", required=True, help="sign_update's EdDSA signature")
    p.add_argument("--changelog", help="CHANGELOG.md, for the release notes")
    p.add_argument("--link", help="the release page")
    p.add_argument("--feed-link", default="https://github.com/fernandogarzaaa/HERON-Project/releases")
    p.add_argument("--title", default="Heron")
    p.add_argument("--minimum-system-version", default="14.0")
    p.add_argument("--pub-date", help="RFC 822 date; default now")
    p.add_argument("--keep", type=int, default=10, help="how many items to keep")
    args = p.parse_args(argv)
    if args.length <= 0:
        raise SystemExit("--length must be positive")
    tree = build(args)
    tree.write(args.out, encoding="utf-8", xml_declaration=True)
    print(f"Wrote {args.out}: {args.title} {args.version} -> {args.url}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
