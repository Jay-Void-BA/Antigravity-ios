#!/usr/bin/env bash
set -euo pipefail

rustup toolchain install 1.91.1 --profile minimal --target aarch64-apple-ios
printf 'RUSTUP_TOOLCHAIN=1.91.1\n' >> "$GITHUB_ENV"

zig_requirement='ziglang==0.14.1 --hash=sha256:eae7d46746b8e80a4d1a8369b09f7a6aace973ee39207b1b63cfb6bb086e84dc'
printf '%s\n' "$zig_requirement" > "$RUNNER_TEMP/agy-zig-requirements.txt"
python3 -m pip --disable-pip-version-check install --only-binary=:all: --require-hashes \
    --target "$RUNNER_TEMP/agy-zig" -r "$RUNNER_TEMP/agy-zig-requirements.txt"
printf 'ZIG=%s/agy-zig/ziglang/zig\n' "$RUNNER_TEMP" >> "$GITHUB_ENV"
