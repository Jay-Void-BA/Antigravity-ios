#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Build the production process launchers against the macOS iSH used by guest CI.
ish="$PWD/deps/ish"
native="$ish/build-native"
rootfs="${1:-$PWD/deps/resources/alpine-rootfs}"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
ln -s "$ish" "$scratch/ish"

xcrun clang -O2 -fobjc-arc -DGUEST_ARM64=1 -DISH_INTERNAL=1 \
    -I "$scratch" -I "$ish" -I src/ios/iSH \
    tests/ProcessBridgeRegression.m src/ios/iSH/ISHProcessArguments.m \
    src/ios/iSH/ISHInteractiveProcess.m src/ios/iSH/ISHShellExecutor.m \
    "$native/libish.a" "$native/libish_emu.a" "$native/libfakefs.a" \
    -framework Foundation -lsqlite3 -o "$scratch/process-bridge"

python3 - "$scratch/process-bridge" "$rootfs" <<'PY'
import subprocess
import sys

subprocess.run(sys.argv[1:], check=True, timeout=45)
PY
