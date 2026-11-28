#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
src="$repo_dir/src/native"
swift_min_ios=16.0
platform="${1:-iphoneos}"

case "$platform" in
    iphoneos)
        output="${2:-$repo_dir/deps/libs}"
        rust_target=aarch64-apple-ios
        zig_target="aarch64-ios.$swift_min_ios"
        ;;
    iphonesimulator)
        output="${2:-$repo_dir/deps/libs/iphonesimulator}"
        rust_target=aarch64-apple-ios-sim
        zig_target="aarch64-ios.$swift_min_ios-simulator"
        ;;
    host)
        output="${2:?host build needs an output directory}"
        rust_target="$("${RUSTC:-rustc}" -vV | sed -n 's/^host: //p')"
        zig_target=native
        ;;
    *)
        echo "Unknown native platform: $platform" >&2
        exit 1
        ;;
esac

mkdir -p "$output"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

IPHONEOS_DEPLOYMENT_TARGET="$swift_min_ios" "${RUSTC:-rustc}" --edition=2021 \
    --crate-name agy_zip --crate-type staticlib --target "$rust_target" \
    -C opt-level=3 -C panic=abort -C lto=fat -C codegen-units=1 \
    "$src/rootfs_zip.rs" -o "$output/libagy_zip.a"

"${ZIG:-zig}" build-obj "$src/terminal_ascii.zig" -target "$zig_target" \
    -O ReleaseSafe -fPIC --cache-dir "$scratch/cache" --global-cache-dir "$scratch/global" \
    -femit-bin="$scratch/terminal_ascii.o"
ar rcs "$output/libagy_terminal.a" "$scratch/terminal_ascii.o"
