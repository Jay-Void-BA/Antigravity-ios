#!/usr/bin/env bash
set -euo pipefail

# Smoke-test the built Alpine aarch64 rootfs & Antigravity CLI inside native iSH-ARM64.
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ISH_BIN="${ISH_BIN:-$ROOT_DIR/deps/ish/build-native/ish}"
ROOTFS_DIR="${ROOTFS_DIR:-$ROOT_DIR/deps/resources/alpine-rootfs}"

[ -x "$ISH_BIN" ] || { echo "ERROR: native ish binary not found at $ISH_BIN" >&2; exit 1; }
[ -d "$ROOTFS_DIR/data" ] || { echo "ERROR: rootfs not found at $ROOTFS_DIR" >&2; exit 1; }

echo "==> 1. Verifying Alpine base tools inside iSH-ARM64..."
"$ISH_BIN" -f "$ROOTFS_DIR" /bin/sh -c '
set -e
uname -a
cat /etc/alpine-release
bash --version | head -n 1
git --version
curl --version | head -n 1
python3 --version
jq --version
test -s /etc/ssl/certs/ca-certificates.crt
echo "ALPINE_BASE_OK"
'

echo "==> 2. Verifying Antigravity CLI (agy --version) inside iSH-ARM64..."
"$ISH_BIN" -f "$ROOTFS_DIR" /bin/sh -c '
set -e
export HOME=/root
export GODEBUG=asyncpreemptoff=1
export GOMAXPROCS=2
export SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
export PATH=/root/.local/bin:/usr/local/bin:/usr/bin:/bin
which agy
agy --version
'

echo "==> 3. Verifying Antigravity ACP JSON-RPC initialize handshake inside iSH-ARM64..."
ACP_OUT="$("$ISH_BIN" -f "$ROOTFS_DIR" /bin/sh -c '
export HOME=/root
export GODEBUG=asyncpreemptoff=1
export GOMAXPROCS=2
export SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
printf "%s\n" "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":1,\"clientCapabilities\":{},\"clientInfo\":{\"name\":\"antigravity-ios-ci\",\"version\":\"1.0.0\"}}}" | agy acp 2>/tmp/acp-ci-err.log | head -n 1
' || true)"

echo "ACP response: $ACP_OUT"
if echo "$ACP_OUT" | grep -q '"Antigravity ACP Server"'; then
    echo "OK: Antigravity ACP Server responded cleanly inside iSH-ARM64!"
else
    echo "WARN: ACP handshake did not return expected server banner; inspecting stderr..."
    "$ISH_BIN" -f "$ROOTFS_DIR" /bin/sh -c 'cat /tmp/acp-ci-err.log 2>/dev/null || true'
    exit 1
fi
