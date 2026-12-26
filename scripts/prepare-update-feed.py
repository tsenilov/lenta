#!/usr/bin/env python3
"""Offline draft preparation and final verification, without publication or signing credentials.

1. Upload the signed ZIP to the draft and save its GitHub asset response.
   Pass that JSON, the ZIP, update-signature.json and reviewed release notes to prepare.
2. On the signing Mac use the pinned Sparkle sign_update --disable-signing-warning appcast.xml.
   Run verify with the same inputs. Upload only the exact verified bytes and compare the
   reported digest with the downloaded draft before publishing. Any new ZIP ID requires
   a fresh XML and signature. Keep the existing key and enclosure for build 66.
"""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
from xml.etree import ElementTree as ET
import zipfile

ROOT = Path(__file__).resolve().parents[1]
PUBLIC = ROOT / "Config/update-public-key.txt"
NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
BUNDLE = "org.lenta.clipboard"
ASSETS = "https://api.github.com/repos/tsenilov/lenta/releases/assets/"


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def verify_signature(path, signature):
    require(len(signature) == 64, "invalid signature length")
    with tempfile.TemporaryDirectory() as directory:
        raw = Path(directory) / "signature.bin"
        raw.write_bytes(signature)
        subprocess.run(["xcrun", "swift", ROOT / "scripts/verify-update-signature.swift", path, PUBLIC, raw],
                       check=True, stdout=subprocess.DEVNULL, timeout=120)


def checked_asset(archive, asset, version):
    identifier = asset["id"]
    require(type(identifier) is int and 0 < identifier <= 2**63 - 1 and
            asset["url"] == ASSETS + str(identifier) and asset["state"] == "uploaded" and
            asset["name"] == archive.name == f"Lenta-{version}-macOS.zip" and
            0 < archive.stat().st_size == asset["size"] < 1_000_000_000, "wrong ZIP asset")
    digest = hashlib.sha256()
    with archive.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    require(asset["digest"] == "sha256:" + digest.hexdigest(), "wrong ZIP digest")


def check_bundle(archive, version, build):
    with zipfile.ZipFile(archive) as package:
        entries = [item for item in package.infolist() if item.filename == "Lenta.app/Contents/Info.plist"]
        require(len(entries) == 1 and entries[0].file_size < 1_000_000, "invalid Info.plist")
        info = plistlib.loads(package.read(entries[0]))
    require(info["CFBundleIdentifier"] == BUNDLE and info["CFBundleShortVersionString"] == version
            and info["CFBundleVersion"] == str(build) and info["SUPublicEDKey"] == PUBLIC.read_text().strip()
            and info["SUVerifyUpdateBeforeExtraction"] is True and info["SURequireSignedFeed"] is True
            and info["SURequireFeedBundleIdentifier"] is True and info["SUSignedFeedFailureExpirationInterval"] == 0,
            "ZIP does not match the release or signing policy")


def document(asset, signature, version, build, notes):
    ET.register_namespace("sparkle", NS)
    rss = ET.Element("rss", version="2.0")
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "Lenta updates"
    ET.SubElement(channel, f"{{{NS}}}bundleIdentifier").text = BUNDLE
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = f"Lenta {version}"
    for language, text in notes:
        ET.SubElement(item, "description", {"{http://www.w3.org/XML/1998/namespace}lang": language,
                                           f"{{{NS}}}format": "plain-text"}).text = text
    for name, value in [("version", str(build)), ("shortVersionString", version), ("minimumSystemVersion", "14.0")]:
        ET.SubElement(item, f"{{{NS}}}{name}").text = value
    ET.SubElement(item, "enclosure", {"url": asset["url"], "length": str(asset["size"]),
                                     "type": "application/octet-stream", f"{{{NS}}}edSignature": signature})
    content = ET.tostring(rss, encoding="utf-8", xml_declaration=True)
    require(len(content) + 160 < 1_000_000, "oversized feed")
    ET.fromstring(content)
    return content


def verify_feed(data, content):
    require(data.startswith(content), "unexpected XML bytes")
    match = re.fullmatch(rb"<!-- sparkle-signatures:\nedSignature: ([A-Za-z0-9+/]{86}==)\nlength: ([0-9]+)\n-->\n",
                         data[len(content):])
    require(match and match[2] == str(len(content)).encode(), "missing or invalid Sparkle trailer")
    with tempfile.TemporaryDirectory() as directory:
        source = Path(directory) / "content.xml"
        source.write_bytes(content)
        verify_signature(source, base64.b64decode(match[1], validate=True))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("action", choices=("prepare", "verify"))
    for name in ("archive", "asset", "signature", "notes_en", "notes_ru", "feed"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    require(args.feed.name == "appcast.xml" and not args.feed.is_symlink(), "expected appcast.xml")
    config = json.loads((ROOT / "Config/Version.json").read_bytes())
    version, build = config["version"], config["build"]
    require(re.fullmatch(r"(?:0|[1-9][0-9]{0,4})(?:\.(?:0|[1-9][0-9]{0,4})){2}", version)
            and type(build) is int and build > 0, "invalid release version")
    asset = json.loads(args.asset.read_bytes())
    signature = json.loads(args.signature.read_bytes())["signature"]
    checked_asset(args.archive, asset, version)
    verify_signature(args.archive, base64.b64decode(signature, validate=True))
    check_bundle(args.archive, version, build)
    content = document(asset, signature, version, build,
                       [("en", args.notes_en.read_text(encoding="utf-8")), ("ru", args.notes_ru.read_text(encoding="utf-8"))])
    if args.action == "prepare":
        with args.feed.open("xb") as output:
            output.write(content)
        print("Unsigned feed prepared. Sign and verify before uploading.")
    else:
        require(args.feed.stat().st_size < 1_000_000, "oversized feed")
        data = args.feed.read_bytes()
        verify_feed(data, content)
        print("Verified appcast.xml sha256:" + hashlib.sha256(data).hexdigest())


if __name__ == "__main__":
    main()
