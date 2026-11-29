#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

"${RUSTC:-rustc}" --edition=2021 --test src/native/rootfs_zip.rs -o "$scratch/zip-test"
"$scratch/zip-test"
# The Swift harness tests the Zig object with the same C ABI and link path as the app.
bash deps/build_native.sh host "$scratch"

sources=(src/ios/iSH/Terminal/ANSIParser.swift src/ios/iSH/Terminal/TerminalBuffer.swift
         src/ios/iSH/Terminal/TerminalTypes.swift src/ios/Antigravity/AgyReleaseManifest.swift
         src/ios/iSH/Terminal/TerminalLinkText.swift src/ios/iSH/FileBrowserIO.swift
         tests/NativeRegression.swift)
libraries=(-lagy_zip -lagy_terminal -lz)
if [ "$(uname -s)" = Darwin ]; then
    sources+=(src/ios/iSH/StreamingZIPExtractor.swift src/ios/iSH/FakefsMetadata.swift)
    libraries+=(-lsqlite3)
fi
"${SWIFTC:-swiftc}" -swift-version 5 -O -module-cache-path "$scratch/swift-cache" \
    -import-objc-header src/native/AntigravityNative.h \
    -L "$scratch" "${libraries[@]}" "${sources[@]}" \
    -o "$scratch/native-regression"

python3 - "$scratch" "${1:-}" <<'PY'
from pathlib import Path, PurePosixPath
from sys import argv
from zipfile import ZipFile, ZIP_DEFLATED

def check_default_agents(paths):
    config_scopes = {
        ("root", ".gemini", "config"),
        ("root", ".gemini", "antigravity-cli"),
    }
    for path in paths:
        parts = path.parts
        for index, part in enumerate(parts):
            if part != "agents":
                continue
            scope = parts[:index]
            if scope in config_scopes or scope[-1:] == (".agents",):
                raise SystemExit(f"Packaged custom agent: {path}")
            if scope[-2:-1] == ("plugins",):
                plugin_scope = scope[:-2]
                if plugin_scope in config_scopes or plugin_scope[-1:] == (".agents",):
                    raise SystemExit(f"Packaged plugin agent: {path}")

overlay = Path("src/ios/default_mount")
check_default_agents(
    path.relative_to(overlay) for path in overlay.rglob("*") if path.is_symlink() or not path.is_dir()
)
if argv[2]:
    with ZipFile(argv[2]) as packaged:
        data = PurePosixPath("alpine-rootfs/data")
        check_default_agents(
            path.relative_to(data)
            for entry in packaged.infolist()
            if not entry.is_dir()
            for path in [PurePosixPath(entry.filename)]
            if path.is_relative_to(data)
        )
print("Default overlay and bundled rootfs contain no custom agents" if argv[2] else "Default overlay contains no custom agents")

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
