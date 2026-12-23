#!/bin/sh
# Local QA only. The release paste test lives in verify-paste.py.
set -eu

case "$#:${1-}" in
    '0:'|'1:--build-only') ;;
    *) echo "Usage: sh scripts/verify-named-paste.sh [--build-only]" >&2; exit 2 ;;
esac

scripts=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$scripts")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/lenta-named-paste.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
app="$scratch/Receiver.app/Contents"
mkdir -p "$app/MacOS" "$scratch/state"
sparkle="$repo/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64"
if [ ! -d "$sparkle/Sparkle.framework" ]; then
    swift package --package-path "$repo" resolve
fi

xcrun swiftc -target "$(uname -m)-apple-macosx14.0" -module-name LentaCore -package-name Lenta \
    -module-cache-path "$scratch/module-cache" \
    -emit-module -emit-module-path "$scratch/LentaCore.swiftmodule" -emit-library -static \
    "$repo"/Sources/LentaCore/*.swift -o "$scratch/libLentaCore.a"
xcrun swiftc -target "$(uname -m)-apple-macosx14.0" -parse-as-library \
    -module-cache-path "$scratch/module-cache" \
    -I "$scratch" -L "$scratch" -lLentaCore -F "$sparkle" -Xlinker -rpath -Xlinker "$sparkle" \
    "$repo/Sources/Lenta/Diagnostic.swift" "$repo/Sources/Lenta/ErrorBanner.swift" \
    "$repo/Sources/Lenta/PastePermission.swift" "$repo/Sources/Lenta/PasteEventPoster.swift" \
    "$scripts/NamedPasteSmoke.swift" -o "$scratch/Sender"

cp "$scratch/Sender" "$app/MacOS/Receiver"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.lenta.qa.named-paste-receiver</string>
<key>CFBundleExecutable</key><string>Receiver</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleName</key><string>Lenta Named Paste Test</string>
</dict></plist>
PLIST
plutil -lint "$app/Info.plist"

if [ "${1-}" = --build-only ]; then
    echo "LENTA_NAMED_PASTE_BUILT"
    exit 0
fi
codesign --force --sign - "$scratch/Receiver.app"
"$scratch/Sender" "$scratch/Receiver.app" "$scratch/state"
