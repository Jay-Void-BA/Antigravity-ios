#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AOT_DIR="$SCRIPT_DIR/aot"
MIN_IOS="${IOS_DEPLOYMENT_TARGET:-16.0}"
PLATFORM="${PLATFORM:-iphoneos}"

case "$PLATFORM" in
    iphoneos)
        OBJ_DIR="$AOT_DIR/.build"
        OUT_DIR="$SCRIPT_DIR/libs"
        MIN_FLAG="-miphoneos-version-min=$MIN_IOS"
        ;;
    iphonesimulator)
        OBJ_DIR="$AOT_DIR/.build-iphonesimulator"
        OUT_DIR="$SCRIPT_DIR/libs/iphonesimulator"
        MIN_FLAG="-mios-simulator-version-min=$MIN_IOS"
        ;;
    *) echo "Unknown PLATFORM=$PLATFORM" >&2; exit 1 ;;
esac

OUT="$OUT_DIR/libish_aot.a"
SDK="$(xcrun --sdk "$PLATFORM" --show-sdk-path)"
mkdir -p "$OBJ_DIR" "$OUT_DIR"

shopt -s nullglob
images=("$AOT_DIR"/aot_*.S)
objs=()
for src in ${images[@]+"${images[@]}"}; do
    obj="$OBJ_DIR/$(basename "${src%.S}").o"
    objs+=("$obj")
    if [ ! "$obj" -nt "$src" ]; then
        xcrun --sdk "$PLATFORM" clang -c -arch arm64 -isysroot "$SDK" "$MIN_FLAG" -o "$obj.tmp" "$src"
        mv "$obj.tmp" "$obj"
    fi
done

if [ ${#objs[@]} -eq 0 ]; then
    stub="$OBJ_DIR/aot_none.o"
    echo 'void ish_aot_none(void) {}' | xcrun --sdk "$PLATFORM" clang -x c -c -arch arm64 \
        -isysroot "$SDK" "$MIN_FLAG" -o "$stub" -
    objs=("$stub")
fi

rm -f "$OUT"
xcrun libtool -static -o "$OUT" "${objs[@]}"
echo "[AOT] Built $OUT ($(du -h "$OUT" | cut -f1), ${#images[@]} image(s))"
