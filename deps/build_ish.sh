#!/bin/bash
set -euo pipefail

# ============================================================================
# iSH-ARM64 Static Library Builder for iOS
# Adapted from OpenMinis/OpenMinis (GPL-3.0)
# Uses OpenMinis/ish-arm64 (deps/ish) to build arm64 guest emulation libraries.
# ============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ISH_DIR="$SCRIPT_DIR/ish"
OUTPUT_LIBS="$SCRIPT_DIR/libs"
OUTPUT_INCLUDE="$SCRIPT_DIR/include"
OUTPUT_RESOURCES="$SCRIPT_DIR/resources"

BUILD_TYPE="release"
PLATFORMS="iphoneos"
for arg in "$@"; do
    case "$arg" in
        clean|debug|release) BUILD_TYPE="$arg" ;;
        --simulator) PLATFORMS="iphonesimulator" ;;
        --all) PLATFORMS="iphoneos iphonesimulator" ;;
        *) echo "Unknown argument: $arg (expected clean|debug|release, --simulator, --all)" >&2; exit 1 ;;
    esac
done

IOS_DEPLOYMENT_TARGET="16.0"

log_info()    { echo "[iSH] $1"; }
log_success() { echo "[iSH] OK: $1"; }
log_warning() { echo "[iSH] WARN: $1"; }
log_error()   { echo "[iSH] ERROR: $1" >&2; exit 1; }

check_prerequisites() {
    command -v python3 >/dev/null || log_error "python3 is required"
    command -v meson   >/dev/null || log_error "meson is required (brew install meson)"
    command -v ninja   >/dev/null || log_error "ninja is required (brew install ninja)"
    xcode-select -p    >/dev/null || log_error "Xcode command line tools are required"

    # Prefer Homebrew LLVM for guest VDSO compilation
    for p in "/opt/homebrew/opt/llvm/bin" "/usr/local/opt/llvm/bin"; do
        if [ -d "$p" ]; then
            export PATH="$p:$PATH"
            break
        fi
    done
    for p in "/opt/homebrew/opt/lld/bin" "/usr/local/opt/lld/bin"; do
        if [ -d "$p" ]; then
            export PATH="$p:$PATH"
            break
        fi
    done
    log_success "Prerequisites check passed"
}

init_submodules() {
    cd "$ISH_DIR"
    if [ ! -d "deps/libapps/.git" ] && [ ! -f "deps/libapps/.git" ]; then
        git submodule update --init --recursive
    fi
    # Guard against _FORTIFY_SOURCE overflow in sys_uname when host nodename > 64 bytes
    if grep -q 'strcpy(uts->hostname, hostname);' "$ISH_DIR/kernel/uname.c"; then
        python3 - "$ISH_DIR/kernel/uname.c" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
s = s.replace(
    'strcpy(uts->hostname, hostname);',
    'snprintf(uts->hostname, sizeof(uts->hostname), "%s", hostname);'
)
open(p, "w").write(s)
PY
        log_info "Patched kernel/uname.c for bounded hostname copy"
    fi
    cd "$SCRIPT_DIR"
}

clean_build() {
    rm -rf "$ISH_DIR/build-ios" "$ISH_DIR/build-ios-sim" "$OUTPUT_LIBS" "$OUTPUT_INCLUDE" "$OUTPUT_RESOURCES"
    log_success "Clean completed"
}

select_platform() {
    PLATFORM="$1"
    case "$PLATFORM" in
        iphoneos)
            BUILD_DIR="$ISH_DIR/build-ios"
            PLATFORM_LIBS="$OUTPUT_LIBS"
            MIN_VERSION_FLAG="-miphoneos-version-min=$IOS_DEPLOYMENT_TARGET"
            ;;
        iphonesimulator)
            BUILD_DIR="$ISH_DIR/build-ios-sim"
            PLATFORM_LIBS="$OUTPUT_LIBS/iphonesimulator"
            MIN_VERSION_FLAG="-mios-simulator-version-min=$IOS_DEPLOYMENT_TARGET"
            ;;
        *) log_error "Unknown platform: $PLATFORM" ;;
    esac
    CROSS_FILE="$BUILD_DIR/ios-cross.txt"
}

setup_cross_compile() {
    mkdir -p "$BUILD_DIR"
    IOS_SDK="$(xcrun --sdk "$PLATFORM" --show-sdk-path)"
    cat > "$CROSS_FILE" << EOF
[binaries]
c = ['clang', '-arch', 'arm64', '-isysroot', '$IOS_SDK', '$MIN_VERSION_FLAG']
ar = 'ar'
strip = 'strip'
pkg-config = 'false'

[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'

[built-in options]
c_args = []
c_link_args = ['-L$IOS_SDK/usr/lib']

[properties]
needs_exe_wrapper = true
sys_root = '$IOS_SDK'
library_dirs = ['$IOS_SDK/usr/lib']
EOF
}

build_ish() {
    log_info "Building iSH libraries for $PLATFORM ($BUILD_TYPE)..."
    cd "$ISH_DIR"

    MESON_BUILDTYPE="release"
    MESON_NDEBUG="true"
    if [ "$BUILD_TYPE" == "debug" ]; then
        MESON_BUILDTYPE="debug"
        MESON_NDEBUG="false"
    fi

    if [ ! -f "$BUILD_DIR/build.ninja" ]; then
        meson setup "$BUILD_DIR" \
            --cross-file "$CROSS_FILE" \
            --buildtype="$MESON_BUILDTYPE" \
            -Db_ndebug="$MESON_NDEBUG" \
            -Dlog="" \
            -Dlog_handler=nslog \
            -Dkernel=ish \
            -Dengine=asbestos \
            -Dguest_arch=arm64 \
            -Djit=true \
            -Djit_emit=false
    else
        meson configure "$BUILD_DIR" \
            --buildtype="$MESON_BUILDTYPE" \
            -Db_ndebug="$MESON_NDEBUG" \
            -Djit=true \
            -Djit_emit=false
    fi

    ninja -C "$BUILD_DIR" libish.a libish_emu.a libfakefs.a
    ninja -C "$BUILD_DIR" vdso/arm64/libvdso.so.elf || log_warning "VDSO build skipped (check LLVM/lld)"

    cd "$SCRIPT_DIR"
    log_success "Built iSH static libraries for $PLATFORM"
}

copy_libs() {
    mkdir -p "$PLATFORM_LIBS"
    cp "$BUILD_DIR/libish.a" "$PLATFORM_LIBS/"
    cp "$BUILD_DIR/libish_emu.a" "$PLATFORM_LIBS/"
    cp "$BUILD_DIR/libfakefs.a" "$PLATFORM_LIBS/"
}

copy_outputs() {
    mkdir -p "$OUTPUT_INCLUDE/ish/emu/arch/arm64"
    mkdir -p "$OUTPUT_INCLUDE/ish/kernel/arch/arm64"
    mkdir -p "$OUTPUT_INCLUDE/ish/fs/proc"
    mkdir -p "$OUTPUT_INCLUDE/ish/util"
    mkdir -p "$OUTPUT_INCLUDE/ish/platform"
    mkdir -p "$OUTPUT_INCLUDE/ish/asbestos/guest-arm64/gadgets-aarch64"
    mkdir -p "$OUTPUT_RESOURCES"

    if [ -f "$BUILD_DIR/vdso/arm64/libvdso.so.elf" ]; then
        cp "$BUILD_DIR/vdso/arm64/libvdso.so.elf" "$OUTPUT_RESOURCES/"
    elif [ -f "$BUILD_DIR/vdso/libvdso.so.elf" ]; then
        cp "$BUILD_DIR/vdso/libvdso.so.elf" "$OUTPUT_RESOURCES/"
    fi

    cp "$ISH_DIR/debug.h" "$ISH_DIR/misc.h" "$ISH_DIR/xX_main_Xx.h" "$OUTPUT_INCLUDE/ish/"
    cp "$ISH_DIR"/emu/*.h "$OUTPUT_INCLUDE/ish/emu/"
    cp "$ISH_DIR"/emu/arch/arm64/*.h "$OUTPUT_INCLUDE/ish/emu/arch/arm64/" 2>/dev/null || true
    cp "$ISH_DIR"/kernel/*.h "$OUTPUT_INCLUDE/ish/kernel/"
    cp "$ISH_DIR"/kernel/arch/arm64/*.h "$OUTPUT_INCLUDE/ish/kernel/arch/arm64/" 2>/dev/null || true
    cp "$ISH_DIR"/fs/*.h "$OUTPUT_INCLUDE/ish/fs/"
    cp "$ISH_DIR"/fs/proc/*.h "$OUTPUT_INCLUDE/ish/fs/proc/" 2>/dev/null || true
    cp "$ISH_DIR"/util/*.h "$OUTPUT_INCLUDE/ish/util/" 2>/dev/null || true
    cp "$ISH_DIR"/platform/*.h "$OUTPUT_INCLUDE/ish/platform/"
    cp "$ISH_DIR"/asbestos/*.h "$OUTPUT_INCLUDE/ish/asbestos/"
    cp "$ISH_DIR"/asbestos/guest-arm64/gadgets-aarch64/*.h "$OUTPUT_INCLUDE/ish/asbestos/guest-arm64/gadgets-aarch64/" 2>/dev/null || true
    cp "$ISH_DIR"/asbestos/gadgets-generic.h "$OUTPUT_INCLUDE/ish/asbestos/" 2>/dev/null || true

    if [ -f "$BUILD_DIR/cpu-offsets.h" ]; then
        cp "$BUILD_DIR/cpu-offsets.h" "$OUTPUT_INCLUDE/ish/"
    fi
    if [ -f "$ISH_DIR/deps/config.h" ]; then
        mkdir -p "$OUTPUT_INCLUDE/ish/deps"
        cp "$ISH_DIR/deps/config.h" "$OUTPUT_INCLUDE/ish/deps/"
    fi
    if [ -d "$ISH_DIR/app/RootfsPatch.bundle" ]; then
        rm -rf "$OUTPUT_RESOURCES/RootfsPatch.bundle"
        cp -R "$ISH_DIR/app/RootfsPatch.bundle" "$OUTPUT_RESOURCES/"
    fi
}

create_umbrella_header() {
    cat > "$OUTPUT_INCLUDE/ish/ish.h" << 'EOF'
#ifndef ISH_H
#define ISH_H

#include "misc.h"
#include "debug.h"
#include "util/verbosetrace.h"

#include "kernel/init.h"
#include "kernel/task.h"
#include "kernel/calls.h"
#include "kernel/fs.h"
#include "kernel/memory.h"
#include "kernel/signal.h"
#include "kernel/errno.h"

#include "fs/fd.h"
#include "fs/stat.h"
#include "fs/tty.h"
#include "fs/fake.h"
#include "fs/real.h"
#include "fs/poll.h"
#include "fs/dev.h"

#include "emu/cpu.h"
#include "emu/tlb.h"
#include "emu/mmu.h"
#if defined(GUEST_X86)
#include "emu/float80.h"
#endif

#include "platform/platform.h"

#endif /* ISH_H */
EOF
}

main() {
    if [ "$BUILD_TYPE" == "clean" ]; then
        clean_build
        exit 0
    fi
    [ -d "$ISH_DIR" ] || log_error "iSH submodule missing at $ISH_DIR (run git submodule update --init --recursive)"

    check_prerequisites
    init_submodules
    for platform in $PLATFORMS; do
        select_platform "$platform"
        setup_cross_compile
        build_ish
        copy_libs
        if [ "$PLATFORM" == "iphoneos" ] || [ ! -f "$OUTPUT_INCLUDE/ish/ish.h" ]; then
            copy_outputs
            create_umbrella_header
        fi
        IOS_DEPLOYMENT_TARGET="$IOS_DEPLOYMENT_TARGET" PLATFORM="$PLATFORM" \
            bash "$SCRIPT_DIR/build_aot.sh"
    done
    ls -lh "$OUTPUT_LIBS"/*.a
}

main "$@"
