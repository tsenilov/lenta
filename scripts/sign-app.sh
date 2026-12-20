#!/bin/bash
set -euo pipefail

app_dir="${1:?Expected an app bundle}"
identity="${DEVELOPER_ID_IDENTITY:-}"
if [[ -z "$identity" ]]; then
  codesign --force --deep --sign - "$app_dir"
else
  # Require an exact, usable Developer ID Application identity. Avoid a
  # silent fallback to ad hoc or a development certificate on release hosts.
  security find-identity -v -p codesigning | python3 -c '
import os, re, sys
wanted = os.environ["DEVELOPER_ID_IDENTITY"]
valid = re.findall(r"^\s*\d+\) ([0-9A-Fa-f]{40}) \"(Developer ID Application: [^\"]+)\"", sys.stdin.read(), re.M)
if sum(wanted in pair for pair in valid) != 1:
    raise SystemExit("Expected one valid Developer ID Application certificate with a private key.")
'
  framework="$app_dir/Contents/Frameworks/Sparkle.framework"
  version="$framework/Versions/B"
  # Sign inside out. Sparkle ships with entitlements on its helper services.
  for target in "$version/XPCServices/Downloader.xpc" "$version/XPCServices/Installer.xpc" \
                "$version/Autoupdate" "$version/Updater.app" "$framework" "$app_dir"; do
    codesign --force --options runtime --timestamp --preserve-metadata=entitlements \
      --sign "$identity" "$target"
    codesign --verify --strict "$target"
  done
fi
codesign --verify --deep --strict "$app_dir"
