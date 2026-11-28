#!/bin/bash
set -euo pipefail

# ============================================================================
# Alpine Linux aarch64 + Antigravity CLI Rootfs Builder for iSH-ARM64
#
# Builds the bundled Alpine 3.21 aarch64 fakefs image containing:
#   - Alpine 3.21 minirootfs (aarch64)
#   - Core CLI tools: bash, ca-certificates, curl, git, jq, openssh-client, python3
#   - Official Google Antigravity CLI (linux_arm64_musl, SHA-512 verified)
#
# Output:
#   deps/resources/alpine-rootfs/       (unpacked fakefs, also used for CI smoke tests)
#   deps/resources/alpine-rootfs.zip    (bundled in iOS app)
#   deps/resources/agy-version.txt      (bundled agy CLI version string)
# ============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ISH_DIR="$SCRIPT_DIR/ish"
OUTPUT_DIR="$SCRIPT_DIR/resources"
CACHE_DIR="$SCRIPT_DIR/.cache"

ALPINE_VERSION="${ALPINE_VERSION:-3.21}"
ALPINE_MINOR="${ALPINE_MINOR:-0}"
ALPINE_ARCH="aarch64"
ALPINE_MIRROR="https://dl-cdn.alpinelinux.org/alpine"
AGY_MANIFEST_URL="https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_arm64_musl.json"
BUNDLE_AGY="${BUNDLE_AGY:-1}"

log()  { printf '\033[1;34m[rootfs] %s\033[0m\n' "$*"; }
ok()   { printf '\033[1;32m[rootfs] OK: %s\033[0m\n' "$*"; }
fail() { printf '\033[1;31m[rootfs] ERROR: %s\033[0m\n' "$*" >&2; exit 1; }

# Ensure Homebrew LLVM/lld/libarchive are visible to meson
for p in "/opt/homebrew/opt/llvm/bin" "/opt/homebrew/opt/lld/bin" "/usr/local/opt/llvm/bin" "/usr/local/opt/lld/bin"; do
    [ -d "$p" ] && export PATH="$p:$PATH"
done
for p in "/opt/homebrew/opt/libarchive/lib/pkgconfig" "/usr/local/opt/libarchive/lib/pkgconfig"; do
    [ -d "$p" ] && export PKG_CONFIG_PATH="$p:${PKG_CONFIG_PATH:-}"
done

check_prerequisites() {
    command -v curl    >/dev/null || fail "curl is required"
    command -v meson   >/dev/null || fail "meson is required"
    command -v ninja   >/dev/null || fail "ninja is required"
    command -v python3 >/dev/null || fail "python3 is required"
    command -v zip     >/dev/null || fail "zip is required"
    ok "Prerequisites verified"
}

build_native_ish() {
    local BUILD_DIR="$ISH_DIR/build-native"
    log "Building native host iSH-ARM64 CLI & tools/fakefsify..."
    # Guard against _FORTIFY_SOURCE overflow in sys_uname on runners with long hostnames (> 64 chars)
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
        log "Patched kernel/uname.c for bounded hostname copy"
    fi
    cd "$ISH_DIR"
    if [ ! -f "$BUILD_DIR/build.ninja" ]; then
        meson setup "$BUILD_DIR" \
            --buildtype=release \
            -Dlog="" \
            -Dkernel=ish \
            -Dengine=asbestos \
            -Dguest_arch=arm64
    fi
    ninja -C "$BUILD_DIR" ish tools/fakefsify
    [ -x "$BUILD_DIR/ish" ] || fail "native ish binary missing"
    [ -x "$BUILD_DIR/tools/fakefsify" ] || fail "tools/fakefsify missing (ensure libarchive is installed)"
    cd "$SCRIPT_DIR"
    ok "Native iSH & fakefsify ready"
}

download_alpine() {
    mkdir -p "$CACHE_DIR"
    local ROOTFS_FILE="alpine-minirootfs-${ALPINE_VERSION}.${ALPINE_MINOR}-${ALPINE_ARCH}.tar.gz"
    local ROOTFS_PATH="$CACHE_DIR/$ROOTFS_FILE"
    local ROOTFS_URL="${ALPINE_MIRROR}/v${ALPINE_VERSION}/releases/${ALPINE_ARCH}/${ROOTFS_FILE}"
    if [ ! -f "$ROOTFS_PATH" ]; then
        log "Downloading $ROOTFS_URL..."
        curl -fsSL -o "$ROOTFS_PATH" "$ROOTFS_URL"
    fi
    ok "Alpine minirootfs ready ($(du -h "$ROOTFS_PATH" | cut -f1))"
}

create_fakefs() {
    local ROOTFS_FILE="alpine-minirootfs-${ALPINE_VERSION}.${ALPINE_MINOR}-${ALPINE_ARCH}.tar.gz"
    local ROOTFS_PATH="$CACHE_DIR/$ROOTFS_FILE"
    local FAKEFSIFY="$ISH_DIR/build-native/tools/fakefsify"
    local OUTPUT_ROOTFS="$OUTPUT_DIR/alpine-rootfs"

    rm -rf "$OUTPUT_ROOTFS"
    mkdir -p "$OUTPUT_DIR"
    log "Converting Alpine minirootfs to fakefs..."
    "$FAKEFSIFY" "$ROOTFS_PATH" "$OUTPUT_ROOTFS"
    [ -d "$OUTPUT_ROOTFS/data" ] && [ -f "$OUTPUT_ROOTFS/meta.db" ] || fail "fakefs creation failed"
    ok "Base fakefs created"
}

provision_guest_packages() {
    local ISH_BIN="$ISH_DIR/build-native/ish"
    local OUTPUT_ROOTFS="$OUTPUT_DIR/alpine-rootfs"

    log "Installing Alpine packages inside iSH-ARM64 guest..."
    "$ISH_BIN" -f "$OUTPUT_ROOTFS" /bin/sh <<'GUEST_EOF'
set -e
printf 'nameserver 8.8.8.8\nnameserver 1.1.1.1\n' > /etc/resolv.conf
cat > /etc/apk/repositories <<'REPOS'
https://dl-cdn.alpinelinux.org/alpine/v3.21/main
https://dl-cdn.alpinelinux.org/alpine/v3.21/community
REPOS

apk update >/dev/null
apk add --no-cache --no-progress \
    bash \
    ca-certificates \
    curl \
    git \
    jq \
    openssh-client \
    python3 \
    py3-pip \
    ripgrep \
    tar \
    gzip

update-ca-certificates 2>/dev/null || true

mkdir -p /root/workspace /root/.local/bin /root/.gemini/antigravity-cli /usr/local/bin /etc/profile.d /tmp
chmod 1777 /tmp
rm -rf /var/cache/apk/* /tmp/*
echo "Guest packages OK: bash=$(bash --version | head -n1), git=$(git --version), python=$(python3 --version)"
GUEST_EOF
    ok "Alpine packages installed inside fakefs"
}

install_antigravity_cli() {
    local ISH_BIN="$ISH_DIR/build-native/ish"
    local OUTPUT_ROOTFS="$OUTPUT_DIR/alpine-rootfs"

    if [ "$BUNDLE_AGY" != "1" ]; then
        log "BUNDLE_AGY=0: skipping bundled agy binary (will be downloaded on device)"
        echo "on-demand" > "$OUTPUT_DIR/agy-version.txt"
        return 0
    fi

    log "Fetching official Antigravity CLI manifest ($AGY_MANIFEST_URL)..."
    local MANIFEST_JSON
    MANIFEST_JSON="$(curl -fsSL "$AGY_MANIFEST_URL")"

    local AGY_VERSION AGY_URL AGY_SHA512
    AGY_VERSION="$(python3 -c 'import json,sys; d=json.loads(sys.stdin.read()); print(d["version"])' <<< "$MANIFEST_JSON")"
    AGY_URL="$(python3 -c 'import json,sys; d=json.loads(sys.stdin.read()); print(d["url"])' <<< "$MANIFEST_JSON")"
    AGY_SHA512="$(python3 -c 'import json,sys; d=json.loads(sys.stdin.read()); print(d["sha512"])' <<< "$MANIFEST_JSON")"

    log "Latest Antigravity CLI (linux_arm64_musl): v${AGY_VERSION}"
    local TAR_PATH="$CACHE_DIR/agy-${AGY_VERSION}-linux_arm64_musl.tar.gz"
    if [ ! -f "$TAR_PATH" ]; then
        log "Downloading $AGY_URL..."
        curl -fsSL -o "$TAR_PATH" "$AGY_URL"
    fi

    local ACTUAL_SHA512
    if command -v shasum >/dev/null 2>&1; then
        ACTUAL_SHA512="$(shasum -a 512 "$TAR_PATH" | awk '{print $1}')"
    else
        ACTUAL_SHA512="$(sha512sum "$TAR_PATH" | awk '{print $1}')"
    fi
    if [ "$ACTUAL_SHA512" != "$AGY_SHA512" ]; then
        rm -f "$TAR_PATH"
        fail "SHA-512 mismatch for agy tarball! expected=$AGY_SHA512 got=$ACTUAL_SHA512"
    fi
    ok "SHA-512 verified for Antigravity CLI v${AGY_VERSION}"

    local STAGE_DIR="$CACHE_DIR/agy-stage"
    rm -rf "$STAGE_DIR"
    mkdir -p "$STAGE_DIR/usr/local/bin" "$STAGE_DIR/etc"
    tar -xzf "$TAR_PATH" -C "$STAGE_DIR"
    if [ -f "$STAGE_DIR/antigravity" ]; then
        mv "$STAGE_DIR/antigravity" "$STAGE_DIR/usr/local/bin/agy"
    elif [ -f "$STAGE_DIR/agy" ]; then
        mv "$STAGE_DIR/agy" "$STAGE_DIR/usr/local/bin/agy"
    else
        fail "Could not locate extracted antigravity binary"
    fi
    chmod 0755 "$STAGE_DIR/usr/local/bin/agy"
    printf '%s\n' "$AGY_VERSION" > "$STAGE_DIR/etc/antigravity-version"
    printf '%s\n' "$AGY_VERSION" > "$OUTPUT_DIR/agy-version.txt"

    log "Streaming agy binary into fakefs..."
    COPYFILE_DISABLE=1 tar -czf "$CACHE_DIR/agy-payload.tgz" -C "$STAGE_DIR" usr etc
    "$ISH_BIN" -f "$OUTPUT_ROOTFS" /bin/sh -c 'cd / && tar -xzf - && chmod 0755 /usr/local/bin/agy && ln -sf /usr/local/bin/agy /usr/local/bin/antigravity && ln -sf /usr/local/bin/agy /root/.local/bin/agy' < "$CACHE_DIR/agy-payload.tgz"
    rm -rf "$STAGE_DIR" "$CACHE_DIR/agy-payload.tgz"
    ok "Installed agy v${AGY_VERSION} into /usr/local/bin/agy"
}

configure_rootfs() {
    local ISH_BIN="$ISH_DIR/build-native/ish"
    local OUTPUT_ROOTFS="$OUTPUT_DIR/alpine-rootfs"

    log "Configuring shell profile, motd, and default workspace inside fakefs..."
    "$ISH_BIN" -f "$OUTPUT_ROOTFS" /bin/sh <<'GUEST_EOF'
set -e
cat > /etc/motd <<'MOTD'

   ___        __  _                       _ __
  / _ | ___  / /_(_)__ ________ __  __(_) /___ __
 / __ |/ _ \/ __/ / _ `/ __/ _ `/ |/ / / __/ // /
/_/ |_/_//_/\__/_/\_, /_/  \_,_/|___/_/\__/\_, /
                 /___/                    /___/
  Local Antigravity on iOS · Alpine Linux aarch64 (iSH-ARM64)
  Run `agy` to launch Antigravity CLI, or `agy --version` to verify.

MOTD

cat >> /etc/profile <<'PROFILE'

# Antigravity iOS (iSH-ARM64) Environment
export PS1='\u@antigravity:\w\$ '
export TERM=xterm-256color
export HOME=/root
export LANG=C.UTF-8
export CHARSET=UTF-8
export SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
export GODEBUG=asyncpreemptoff=1
export GOMAXPROCS=2
export PATH=/root/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export BROWSER=/usr/local/bin/agy-open

alias ll='ls -la'
alias la='ls -A'
alias l='ls -CF'
alias grep='grep --color=auto'

if [ -d /etc/profile.d ]; then
    for f in /etc/profile.d/*.sh; do
        [ -r "$f" ] && . "$f"
    done
fi

cd /root/workspace 2>/dev/null || cd ~
PROFILE
GUEST_EOF
    ok "Rootfs configured"
}

create_zip_archive() {
    local ZIP_FILE="$OUTPUT_DIR/alpine-rootfs.zip"
    rm -f "$ZIP_FILE"
    log "Packaging $ZIP_FILE..."
    cd "$OUTPUT_DIR"
    zip -r -q "alpine-rootfs.zip" "alpine-rootfs" \
        -x "*.db-shm" \
        -x "*.db-wal" \
        -x "*/._*" \
        -x "__MACOSX/*"
    cd "$SCRIPT_DIR"
    [ -f "$ZIP_FILE" ] || fail "ZIP creation failed"
    ok "Created $ZIP_FILE ($(du -h "$ZIP_FILE" | cut -f1))"
}

main() {
    case "${1:-}" in
        clean)
            rm -rf "$OUTPUT_DIR/alpine-rootfs" "$OUTPUT_DIR/alpine-rootfs.zip" "$OUTPUT_DIR/agy-version.txt" "$ISH_DIR/build-native" "$CACHE_DIR"
            ok "Cleaned rootfs artifacts"
            exit 0
            ;;
    esac

    check_prerequisites
    build_native_ish
    download_alpine
    create_fakefs
    provision_guest_packages
    install_antigravity_cli
    configure_rootfs
    create_zip_archive
}

main "$@"
