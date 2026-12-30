#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Only the packaging step needs the optional developer-supplied desktop client.
desktop_client="${LENTA_GOOGLE_DESKTOP_CLIENT:-}"
unset LENTA_GOOGLE_DESKTOP_CLIENT
if [[ "$(uname -s)" != Darwin ]]; then
  echo "Lenta requires macOS and Xcode. This host cannot build AppKit."
  exit 1
fi
# Start from fresh outputs, keeping any previous build outside the new app.
python3 - <<'PYDIST'
from pathlib import Path
import tempfile

dist = Path("dist")
if dist.is_symlink():
    raise SystemExit("Use a real dist directory for a local build.")
dist.mkdir(exist_ok=True)
outputs = {"lenta.app", "qa", "updaterelaunchobserver", "sha256sums"}
previous = [p for p in dist.iterdir() if p.name.casefold() in outputs
            or Path(p.name.casefold()).match("lenta-*-macos.zip")]
if previous:
    backup = Path(tempfile.mkdtemp(prefix="previous.", dir=dist))
    print(f"Saving earlier build files in {backup.resolve()}")
    for path in previous:
        path.rename(backup / path.name)
PYDIST
bash scripts/build-dictation.sh
test -s .build/dictation/libtinyasr.a
export LENTA_DICTATION=1
qa_home="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/lenta-tests.XXXXXX")"
qa_home_contains_only_hosted_metal_mounts() {
  [[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted && -n "${RUNNER_TEMP:-}" ]] || return 1
  python3 - "$qa_home" "$RUNNER_TEMP" <<'PYMETAL'
import os, re, sys
from pathlib import Path

home, runner_temp = map(Path, sys.argv[1:])
node = home
try:
    if home.parent.resolve() != runner_temp.resolve() or not re.fullmatch(r"lenta-tests\.[A-Za-z0-9]{6}", home.name):
        sys.exit(1)
    for name in ("Library", "Developer", "DVTDownloads", "MetalToolchain", "mounts"):
        if node.is_symlink() or os.path.ismount(node) or {entry.name for entry in node.iterdir()} != {name}:
            sys.exit(1)
        node /= name
    if node.is_symlink() or os.path.ismount(node):
        sys.exit(1)
    mounts = list(node.iterdir())
    if mounts and all(not mount.is_symlink() and mount.is_dir() and re.fullmatch(r"[0-9a-f]{40}", mount.name)
                      and os.path.ismount(mount) for mount in mounts):
        sys.exit(0)
except OSError:
    pass
sys.exit(1)
PYMETAL
}
cleanup_qa_home() {
  local build_status="$1" cleanup_status=0
  trap - EXIT
  /bin/rm -rfx -- "$qa_home" || cleanup_status=$?
  if (( build_status != 0 )); then
    exit "$build_status"
  fi
  if [[ -e "$qa_home" || -L "$qa_home" ]]; then
    if qa_home_contains_only_hosted_metal_mounts; then
      echo "::warning title=Lenta test home cleanup::A mounted Xcode Metal toolchain remains in the disposable runner's test home."
      exit 0
    fi
    printf 'Could not completely clean the Lenta test home: %s\n' "$qa_home" >&2
    if (( cleanup_status == 0 )); then
      cleanup_status=1
    fi
  fi
  exit "$cleanup_status"
}
trap 'cleanup_qa_home "$?"' EXIT
mkdir -p "$qa_home/Library/Preferences"
python3 - "$qa_home" <<'PYTEST'
import pathlib, plistlib, sys
path = pathlib.Path(sys.argv[1]) / "Library/Preferences/.GlobalPreferences.plist"
with path.open("wb") as stream:
    plistlib.dump({key: False for key in [
        "NSAutomaticTextCompletionEnabled", "NSAutomaticSpellingCorrectionEnabled",
        "NSAutomaticTextReplacementEnabled", "NSAutomaticDataDetectionEnabled",
        "NSAutomaticLinkDetectionEnabled"]}, stream)
PYTEST
# Run cross-process drag tests separately in an interactive Mac session.
# Give the system drag session its own process, with no pending UI from
# other tests. Both invocations must pass before packaging can start.
drag_test='testRealCardDragInNonactivatingPanelChangesOrder'
CFFIXED_USER_HOME="$qa_home" LENTA_LANGUAGE=ru swift test --skip "ExternalDragTests|$drag_test" -Xswiftc -Xfrontend -Xswiftc -warn-long-expression-type-checking=500
CFFIXED_USER_HOME="$qa_home" LENTA_LANGUAGE=ru swift test --skip-build --filter "$drag_test" 2>&1 | tee "$qa_home/drag-test.log"
if ! grep -Fq "$drag_test]' passed" "$qa_home/drag-test.log"; then
  echo "The required WindowServer drag and hold test did not pass." >&2
  exit 1
fi
# Keep the first test build; language is selected at launch.
CFFIXED_USER_HOME="$qa_home" LENTA_LANGUAGE=en swift test --skip-build --filter LocalizedMediaTests
python3 scripts/test-launch-report.py
python3 -I -B scripts/test-verify-paste.py
python3 scripts/check-localizations.py
version="$(python3 -c 'import json; print(json.load(open("Config/Version.json"))["version"])')"
build_number="$(python3 -c 'import json; print(json.load(open("Config/Version.json"))["build"])')"
app_dir="$PWD/dist/Lenta.app"
mkdir "$app_dir"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources"
swiftc scripts/UpdateRelaunchObserver.swift -o "$PWD/dist/UpdateRelaunchObserver"
if [[ "${LENTA_UNIVERSAL:-0}" == 1 ]]; then
  swift build -c release --product Lenta --arch arm64 --scratch-path .build/arm64
  swift build -c release --product Lenta --arch x86_64 --scratch-path .build/x86_64
  arm_dir="$(swift build -c release --arch arm64 --scratch-path .build/arm64 --show-bin-path)"
  intel_dir="$(swift build -c release --arch x86_64 --scratch-path .build/x86_64 --show-bin-path)"
  framework_dir="$arm_dir/Sparkle.framework"
  lipo -create "$arm_dir/Lenta" "$intel_dir/Lenta" -output "$app_dir/Contents/MacOS/Lenta"
else
  swift build -c release --product Lenta
  binary_dir="$(swift build -c release --show-bin-path)"
  framework_dir="$binary_dir/Sparkle.framework"
  cp "$binary_dir/Lenta" "$app_dir/Contents/MacOS/Lenta"
fi
cp LICENSE "$app_dir/Contents/Resources/Lenta-LICENSE.txt"
cp COPYRIGHT "$app_dir/Contents/Resources/Lenta-COPYRIGHT.txt"
cp Sources/Lenta/Resources/Sparkle-LICENSE.txt "$app_dir/Contents/Resources/Sparkle-LICENSE.txt"
cp THIRD-PARTY.md "$app_dir/Contents/Resources/Lenta-THIRD-PARTY.md"
cp Sources/Lenta/Resources/LentaRibbon.png "$app_dir/Contents/Resources/LentaRibbon.png"
cp Sources/LentaCore/Resources/LentaLocalizations.json "$app_dir/Contents/Resources/LentaLocalizations.json"
if [[ ! -d "$framework_dir" ]]; then
  framework_dir="$(python3 - <<'PYFRAMEWORK'
from pathlib import Path
paths = list(Path('.build').glob('**/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework'))
assert paths, 'Sparkle.framework was not found in SPM artifacts'
print(paths[0].resolve())
PYFRAMEWORK
)"
fi
mkdir -p "$app_dir/Contents/Frameworks"
ditto "$framework_dir" "$app_dir/Contents/Frameworks/Sparkle.framework"
python3 - "$app_dir" <<'PYSPARKLE'
import json, plistlib, sys
from pathlib import Path

lock = json.loads(Path("Package.resolved").read_bytes())
expected, = (pin["state"]["version"] for pin in lock["pins"] if pin["identity"] == "sparkle")
plist = Path(sys.argv[1]) / "Contents/Frameworks/Sparkle.framework/Resources/Info.plist"
if plistlib.loads(plist.read_bytes()).get("CFBundleShortVersionString") != expected:
    raise SystemExit("The packaged Sparkle version does not match Package.resolved.")
PYSPARKLE
update_public_key="$(tr -d '\r\n' < Config/update-public-key.txt)"
swift scripts/make-icon.swift "$app_dir/Contents/Resources/AppIcon.icns" Sources/Lenta/Resources/LentaRibbon.png
cat > "$app_dir/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.lenta.clipboard</string>
<key>CFBundleDevelopmentRegion</key><string>ru</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>ru</string><string>de</string><string>fr</string><string>es</string><string>it</string><string>pt-BR</string><string>ja</string><string>ko</string><string>zh-Hans</string><string>pl</string><string>nl</string><string>zh-Hant</string><string>tr</string><string>id</string><string>vi</string><string>hi</string><string>cs</string><string>sv</string><string>da</string><string>nb</string><string>kk</string></array>
<key>CFBundleName</key><string>Lenta</string>
<key>CFBundleDisplayName</key><string>Lenta</string>
<key>CFBundleExecutable</key><string>Lenta</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${version}</string>
<key>CFBundleVersion</key><string>${build_number}</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSMicrophoneUsageDescription</key><string>Lenta transcribes speech on this Mac when you start dictation.</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
<key>UTExportedTypeDeclarations</key><array><dict>
<key>UTTypeIdentifier</key><string>org.lenta.clip-reference</string>
<key>UTTypeDescription</key><string>Lenta clipboard reference</string>
<key>UTTypeConformsTo</key><array><string>public.data</string></array>
</dict></array>
<key>SUPublicEDKey</key><string>${update_public_key}</string>
<key>SUVerifyUpdateBeforeExtraction</key><true/>
<key>SURequireSignedFeed</key><true/>
<key>SURequireFeedBundleIdentifier</key><true/>
<key>SUSignedFeedFailureExpirationInterval</key><real>0</real>
<key>LentaUpdatesEnabled</key><true/>
<key>SUEnableAutomaticChecks</key><false/>
<key>SUAutomaticallyUpdate</key><false/>
<key>SUSendProfileInfo</key><false/>
<key>SUEnableInstallerLauncherService</key><true/>
</dict></plist>
PLIST
# Use anonymous public updates only. Lenta schedules checks through its own UI.
python3 - "$app_dir" <<'PYLOCAL'
from pathlib import Path
import plistlib, sys

app = Path(sys.argv[1])
info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
if info.get("LentaUpdatesEnabled") is not True or info.get("SUEnableAutomaticChecks") is not False:
    raise SystemExit("Unexpected update configuration in public build.")
if (info.get("SUPublicEDKey") != Path("Config/update-public-key.txt").read_text().strip()
        or info.get("SUVerifyUpdateBeforeExtraction") is not True
        or info.get("SURequireSignedFeed") is not True
        or info.get("SURequireFeedBundleIdentifier") is not True
        or info.get("SUSignedFeedFailureExpirationInterval") != 0):
    raise SystemExit("Unexpected update verification key.")
if "LentaPasteProbeEnabled" in info:
    raise SystemExit("A disposable paste probe cannot be distributed.")
if any(p.name.lower() in {"googleoauth.json", "githubupdates.json"} for p in app.rglob("*")):
    raise SystemExit("Unexpected bundled credentials in local build.")
PYLOCAL
if [[ -n "$desktop_client" ]]; then
  LENTA_GOOGLE_DESKTOP_CLIENT="$desktop_client" python3 -I -B scripts/package-google-client.py "$app_dir"
fi
unset desktop_client
for language in ru en; do
  mkdir -p "$app_dir/Contents/Resources/$language.lproj"
  description="Lenta transcribes speech on this Mac when you start dictation."
  if [[ "$language" == ru ]]; then description="Лента распознаёт речь на этом Mac, когда вы запускаете диктовку."; fi
  printf '"NSMicrophoneUsageDescription" = "%s";\n' "$description" > "$app_dir/Contents/Resources/$language.lproj/InfoPlist.strings"
done
bash scripts/sign-app.sh "$app_dir"
# Preserve executable modes and app metadata inside a distributable ZIP.
ditto -c -k --sequesterRsrc --keepParent "$app_dir" "$PWD/dist/Lenta-${version}-macOS.zip"
paste_probe="$qa_home/Lenta-paste-probe.app"
ditto "$app_dir" "$paste_probe"
/usr/libexec/PlistBuddy -c 'Add :LentaPasteProbeEnabled bool true' "$paste_probe/Contents/Info.plist"
LENTA_CREATE_UPDATE_FIXTURE=0 bash scripts/sign-app.sh "$paste_probe"
for attempt in 1 2 3; do
  python3 scripts/verify-paste.py "$paste_probe/Contents/MacOS/Lenta" "$PWD/dist/qa"
done
python3 scripts/verify-launch.py "$PWD/dist/Lenta-${version}-macOS.zip" "$PWD/dist/qa"
echo "Built: $app_dir"

(cd dist && shasum -a 256 "Lenta-${version}-macOS.zip" > SHA256SUMS)
