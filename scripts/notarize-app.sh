#!/bin/bash
# Run explicitly after the Developer ID build. No credentials in the checkout.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
app="$PWD/dist/Lenta.app"
[[ -d "$app" && ! -L "$app" && ! -L dist ]] || { echo "Build Lenta.app first." >&2; exit 1; }
codesign --verify --deep --strict "$app"
version="$(python3 - "$app" <<'PY'
import json, plistlib, re, sys
from pathlib import Path
p = Path(sys.argv[1]) / "Contents"
info = plistlib.loads((p / "Info.plist").read_bytes())
release = json.loads(Path("Config/Version.json").read_bytes())
if not (info["CFBundleIdentifier"] == "org.lenta.clipboard"
        and info["CFBundleShortVersionString"] == release["version"]
        and info["CFBundleVersion"] == str(release["build"])
        and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", release["version"])
        and info["SUPublicEDKey"] == Path("Config/update-public-key.txt").read_text().strip()
        and info.get("SUVerifyUpdateBeforeExtraction") is True
        and info.get("SURequireSignedFeed") is True
        and info.get("SURequireFeedBundleIdentifier") is True
        and info.get("SUSignedFeedFailureExpirationInterval") == 0
        and "LentaPasteProbeEnabled" not in info
        and not (p / "Resources/GitHubUpdates.json").exists()):
    raise SystemExit("Unexpected release bundle or update configuration.")
print(release["version"])
PY
)"
for arch in arm64 x86_64; do
  details="$(codesign -d --arch "$arch" --verbose=4 "$app" 2>&1)"
  if ! grep -q '^Authority=Developer ID Application:' <<< "$details" ||
     ! grep -q '^Timestamp=' <<< "$details" ||
     ! grep -q 'flags=.*runtime' <<< "$details"; then
    echo "Missing Developer ID, secure timestamp or hardened runtime for $arch." >&2
    exit 1
  fi
done
if [[ "${1:-}" == --check ]]; then
  echo "Developer ID preflight passed. No submission."
  exit 0
fi
[[ "${1:-}" == --submit ]] || { echo 'Choose --check or --submit.' >&2; exit 1; }
: "${NOTARY_PROFILE:?Set the local notarytool credentials profile name}"
work="$(mktemp -d "$PWD/dist/notary.XXXXXX")"
echo "Notary work directory: $work"
ditto "$app" "$work/Lenta.app"
cd "$work"
ditto -c -k --norsrc --keepParent Lenta.app submission.zip
xcrun notarytool submit submission.zip --keychain-profile "$NOTARY_PROFILE" --wait --output-format json > result.json
python3 - <<'PY'
import json
from pathlib import Path
result = json.loads(Path("result.json").read_text())
print("Submission ID:", result["id"])
if result.get("status") != "Accepted":
    raise SystemExit("Not accepted. Inspect the notarization log before retrying.")
PY
xcrun stapler staple Lenta.app
xcrun stapler validate Lenta.app
codesign --verify --strict --deep Lenta.app
spctl --assess --type execute --verbose=2 Lenta.app
zip="Lenta-$version-macOS.zip"
ditto -c -k --norsrc --keepParent Lenta.app "$zip"
shasum -a 256 "$zip" > SHA256SUMS
echo "Sign the stapled archive with the update key: $work/$zip"
