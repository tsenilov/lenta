#!/bin/bash
# Build the dependency-free TinyASR C API without rustup or global installs.
set -euo pipefail
export LC_ALL=C MACOSX_DEPLOYMENT_TARGET=14.0
root="$(cd "$(dirname "$0")/.." && pwd -P)"
out="$root/.build/dictation"
cache="$out/cache"
mkdir -p "$cache"
work="$(mktemp -d "$out/build.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
revision=39021c5372df3d311c9968583c60331e03ab097b
source_sha=47d35f0e606e414104a9d249dba99cc15c35fc46922544ad4a499fce8c7102c8
case "$(uname -m)" in
    arm64) host=aarch64; compiler=363255fc6383e76914f449499d3262fffa7cedbd1f3141f43a042656372ed1f4 ;;
    x86_64) host=x86_64; compiler=d61902508b0d27d80202540b96326879125dbb2c64c87094f095b471d6084f13 ;;
    *) echo "Unsupported macOS architecture" >&2; exit 1 ;;
esac

# Pin the canonical digest of the complete src/ tree, including file names.
verify_source() (
    cd "$1" || exit 1
    test -d src && test -z "$(find src -type l -print)" || exit 1
    digest="$(find src -type f -print0 | sort -z | xargs -0 shasum -a 256 | shasum -a 256)"
    test "${digest%% *}" = "$source_sha"
)
if ! verify_source "$cache/$revision" 2>/dev/null; then
    git init -q "$work/repo"
    git -C "$work/repo" remote add origin https://github.com/dkaraush/tinyasr.git
    git -C "$work/repo" fetch --no-tags --depth=1 --filter=blob:none origin "$revision"
    git -C "$work/repo" checkout "$revision" -- src
    verify_source "$work/repo" || { echo "TinyASR source verification failed" >&2; exit 1; }
    mkdir -p "$cache/$revision"
    cp -R "$work/repo/src" "$cache/$revision/"
fi
cp -R "$cache/$revision/src" "$work/"
verify_source "$work" || { echo "TinyASR cache verification failed" >&2; exit 1; }

# SHA-256 from the 1.101.0 release manifest, 2026-12-24.
extract_component() {
    local package="$1-1.101.0-$2-apple-darwin" digest="$3"
    local file="$cache/$package.tar.xz"
    if [[ ! -f "$file" ]]; then
        curl --fail --location --silent --show-error --retry 3 --proto '=https' \
            "https://static.rust-lang.org/dist/2026-12-24/$package.tar.xz" -o "$work/download"
        echo "$digest  $work/download" | shasum -a 256 -c -
        mv "$work/download" "$file"
    fi
    echo "$digest  $file" | shasum -a 256 -c -
    tar -xf "$file" -C "$work/toolchain" --strip-components 2 "$package/$4"
}
mkdir "$work/toolchain"
extract_component rustc "$host" "$compiler" rustc
extract_component rust-std aarch64 7122678529507c84881fe191fa2be6d28014b9cbf73723853d161680bffe2b0d rust-std-aarch64-apple-darwin
extract_component rust-std x86_64 7ba6198488cbb87776cabcb0b711f885a2f3e7fa8ec33b121c48f52c880a01f3 rust-std-x86_64-apple-darwin

cd "$work"
toolchain/bin/rustc --version
for target in aarch64 x86_64; do
    toolchain/bin/rustc --edition 2024 --crate-name tinyasr --crate-type staticlib \
        --cfg 'feature="std"' --cfg 'feature="c-api"' --target "$target-apple-darwin" \
        -C opt-level=3 -C lto=thin -C codegen-units=1 -C panic=abort \
        --remap-path-prefix "$work=/tinyasr" src/lib.rs -o "$target.a"
done
xcrun lipo -create aarch64.a x86_64.a -output libtinyasr.a
# Xcode and Command Line Tools differ in how they parse -verify_arch.
case "$(xcrun lipo -archs libtinyasr.a)" in
    "arm64 x86_64"|"x86_64 arm64") ;;
    *) echo "Expected both arm64 and x86_64 in TinyASR" >&2; exit 1 ;;
esac
xcrun lipo -info libtinyasr.a
mv libtinyasr.a "$out/libtinyasr.a"
