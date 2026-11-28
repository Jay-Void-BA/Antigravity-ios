#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

"${RUSTC:-rustc}" --edition=2021 --test src/native/rootfs_zip.rs -o "$scratch/zip-test"
"$scratch/zip-test"
"${ZIG:-zig}" test src/native/terminal_ascii.zig -O ReleaseSafe -lc \
    --cache-dir "$scratch/zig-cache" --global-cache-dir "$scratch/zig-global"
bash deps/build_native.sh host "$scratch"

sources=(src/ios/iSH/Terminal/ANSIParser.swift src/ios/iSH/Terminal/TerminalBuffer.swift
         src/ios/iSH/Terminal/TerminalTypes.swift src/ios/Antigravity/AgyReleaseManifest.swift
         tests/NativeRegression.swift)
if [ "$(uname -s)" = Darwin ]; then
    sources+=(src/ios/iSH/StreamingZIPExtractor.swift)
fi
"${SWIFTC:-swiftc}" -swift-version 5 -O -module-cache-path "$scratch/swift-cache" \
    -import-objc-header src/native/AntigravityNative.h \
    -L "$scratch" -lagy_zip -lagy_terminal -lz "${sources[@]}" \
    -o "$scratch/native-regression"

python3 - "$scratch" <<'PY'
from pathlib import Path
from sys import argv
from zipfile import ZipFile, ZIP_DEFLATED

root = Path(argv[1])
with ZipFile(root / "sample.zip", "w") as archive:
    archive.writestr("alpine-rootfs/", b"")
    archive.writestr("alpine-rootfs/notes..txt", b"normal contents")
    archive.writestr("alpine-rootfs/data/hello.txt", b"Alpine\n" * 47000, compress_type=ZIP_DEFLATED)
    archive.comment = b"alpine test"
original = (root / "sample.zip").read_bytes()
(root / "short.zip").write_bytes(original[:-1])
payload = bytearray(original)
at = payload.index(b"normal contents")
payload[at] = ord("N")
(root / "damaged.zip").write_bytes(payload)
PY
"$scratch/native-regression" "$scratch" "$@"
