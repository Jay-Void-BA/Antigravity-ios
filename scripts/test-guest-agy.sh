#!/usr/bin/env bash
set -euo pipefail

# Smoke-test the built Alpine aarch64 rootfs & official Antigravity CLI inside native iSH-ARM64.
# When BUNDLE_AGY=0 (the default for open-source distribution builds), official `agy` is fetched
# into an isolated temporary copy of the rootfs solely for CI verification and removed afterwards,
# ensuring the shipped alpine-rootfs.zip remains 100% open-source.
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ISH_BIN="${ISH_BIN:-$ROOT_DIR/deps/ish/build-native/ish}"
ROOTFS_DIR="${ROOTFS_DIR:-$ROOT_DIR/deps/resources/alpine-rootfs}"
AGY_MANIFEST_URL="https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_arm64_musl.json"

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
test -s /etc/alpine-packages.txt
echo "ALPINE_BASE_OK"
'

TEST_ROOTFS="$ROOTFS_DIR"
TMP_WORK=""
cleanup() {
    if [ -n "$TMP_WORK" ] && [ -d "$TMP_WORK" ]; then
        rm -rf "$TMP_WORK"
    fi
}
trap cleanup EXIT

if [ ! -f "$ROOTFS_DIR/data/usr/local/bin/agy" ]; then
    echo "==> Staging temporary rootfs copy with official agy (CI-only verification, not shipped)..."
    TMP_WORK="$(mktemp -d)"
    cp -R "$ROOTFS_DIR" "$TMP_WORK/rootfs"
    TEST_ROOTFS="$TMP_WORK/rootfs"

    MANIFEST_JSON="$(curl -fsSL "$AGY_MANIFEST_URL")"
    AGY_VERSION="$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["version"])' <<< "$MANIFEST_JSON")"
    AGY_URL="$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["url"])' <<< "$MANIFEST_JSON")"
    AGY_SHA512="$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["sha512"])' <<< "$MANIFEST_JSON")"

    curl -fsSL -o "$TMP_WORK/agy.tar.gz" "$AGY_URL"
    if command -v shasum >/dev/null 2>&1; then
        ACTUAL_SHA512="$(shasum -a 512 "$TMP_WORK/agy.tar.gz" | awk '{print $1}')"
    else
        ACTUAL_SHA512="$(sha512sum "$TMP_WORK/agy.tar.gz" | awk '{print $1}')"
    fi
    [ "$ACTUAL_SHA512" = "$AGY_SHA512" ] || { echo "ERROR: SHA-512 mismatch for agy $AGY_VERSION" >&2; exit 1; }

    mkdir -p "$TMP_WORK/stage/usr/local/bin"
    tar -xzf "$TMP_WORK/agy.tar.gz" -C "$TMP_WORK/stage"
    mv "$TMP_WORK/stage/antigravity" "$TMP_WORK/stage/usr/local/bin/agy"
    chmod 0755 "$TMP_WORK/stage/usr/local/bin/agy"
    COPYFILE_DISABLE=1 tar -czf "$TMP_WORK/payload.tgz" -C "$TMP_WORK/stage" usr
    "$ISH_BIN" -f "$TEST_ROOTFS" /bin/sh -c 'cd / && tar -xzf - && chmod 0755 /usr/local/bin/agy && ln -sf /usr/local/bin/agy /root/.local/bin/agy' < "$TMP_WORK/payload.tgz"
    echo "Staged official agy v${AGY_VERSION} in temporary CI rootfs"
fi

echo "==> 2. Verifying Antigravity CLI (agy --version) inside iSH-ARM64..."
"$ISH_BIN" -f "$TEST_ROOTFS" /bin/sh -c '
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
ACP_OUT="$("$ISH_BIN" -f "$TEST_ROOTFS" /bin/sh -c '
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
    "$ISH_BIN" -f "$TEST_ROOTFS" /bin/sh -c 'cat /tmp/acp-ci-err.log 2>/dev/null || true'
    exit 1
fi

echo "==> 4. Verifying 64-bit SCM_RIGHTS fd-passing + PTY tool completion inside iSH-ARM64..."
PTY_OUT="$("$ISH_BIN" -f "$TEST_ROOTFS" /usr/bin/python3 -c '
import array, fcntl, os, pty, select, socket, subprocess, sys, termios, time

# A) Test 64-bit ARM64 SCM_RIGHTS passing 3 fds (pipe + PTY slave) with MSG_CMSG_CLOEXEC
s1, s2 = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
for attempt in range(16):
    s1.sendall(b"ok")
    msg, _, _, sender = s2.recvmsg(2)
    assert msg == b"ok" and sender is None, (attempt, msg, sender)

master, slave = pty.openpty()
r_pipe, w_pipe = os.pipe()
os.write(w_pipe, b"SCM_PIPE_OK")
os.close(w_pipe)

fds_out = array.array("i", [slave, slave, r_pipe])
s1.sendmsg([b"URPC_HDR"], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, fds_out)])
os.close(slave)
os.close(r_pipe)

MSG_CMSG_CLOEXEC = 0x40000000
msg, ancdata, flags, sender = s2.recvmsg(64, socket.CMSG_SPACE(4 * 4), MSG_CMSG_CLOEXEC)
assert msg == b"URPC_HDR", f"unexpected msg {msg!r}"
assert sender is None, f"unexpected socketpair sender {sender!r}"
fds_in = array.array("i")
for cmsg_level, cmsg_type, cmsg_data in ancdata:
    if cmsg_level == socket.SOL_SOCKET and cmsg_type == socket.SCM_RIGHTS:
        fds_in.frombytes(cmsg_data[:len(cmsg_data) - (len(cmsg_data) % fds_in.itemsize)])
assert len(fds_in) == 3, f"expected 3 fds over SCM_RIGHTS, got {len(fds_in)}: {list(fds_in)}"
for fd in fds_in:
    assert fcntl.fcntl(fd, fcntl.F_GETFD) & fcntl.FD_CLOEXEC, f"fd {fd} missing FD_CLOEXEC"

# Verify pipe fd transferred cleanly
pipe_data = os.read(fds_in[2], 64)
assert pipe_data == b"SCM_PIPE_OK", f"bad pipe data: {pipe_data!r}"
os.close(fds_in[2])

# B) Spawn a child command on the transferred PTY slave with setsid + TIOCSCTTY,
# then verify PTY master drains full output AND reaches EOF immediately (no hang!).
def setup_ctty():
    os.setsid()
    fcntl.ioctl(0, termios.TIOCSCTTY, 0)

proc = subprocess.Popen(
    ["/bin/sh", "-c", "uname -a; echo TOOL_PTY_RETURN_OK"],
    stdin=fds_in[0], stdout=fds_in[1], stderr=fds_in[1],
    preexec_fn=setup_ctty, close_fds=True,
)
os.close(fds_in[0])
os.close(fds_in[1])

os.set_blocking(master, False)
ep = select.epoll()
ep.register(master, select.EPOLLIN | select.EPOLLRDHUP | select.EPOLLET)
chunks = []
deadline = time.monotonic() + 10.0
eof = False
while time.monotonic() < deadline and not eof:
    while True:
        try:
            b = os.read(master, 4096)
            if not b:
                eof = True
                break
            chunks.append(b)
        except BlockingIOError:
            break
        except OSError:
            eof = True
            break
    if not eof:
        ev = ep.poll(1.0)
        if any(m & (select.EPOLLHUP | select.EPOLLERR | select.EPOLLRDHUP) for _, m in ev):
            # Drain any remaining bytes after hangup
            while True:
                try:
                    b = os.read(master, 4096)
                    if not b:
                        break
                    chunks.append(b)
                except OSError:
                    break
            eof = True

rc = proc.wait(timeout=5)
ep.close()
os.close(master)
s1.close()
s2.close()

out = b"".join(chunks).decode("utf-8", "replace")
assert eof, "PTY master did not return EOF after child exited!"
assert rc == 0, f"child exited with {rc}"
assert "TOOL_PTY_RETURN_OK" in out, f"missing output from PTY tool: {out!r}"
print("OK: SCM_RIGHTS (3 fds) + PTY setsid/TIOCSCTTY + EPOLLET EOF returned cleanly!")
')"
printf '%s\n' "$PTY_OUT"
[[ "$PTY_OUT" == *"EPOLLET EOF returned cleanly!"* ]] || exit 1

echo "==> 5. Verifying process exit from a worker thread..."
python3 - "$ISH_BIN" "$TEST_ROOTFS" <<'PY'
import subprocess
import sys

result = subprocess.run(
    [sys.argv[1], "-f", sys.argv[2], "/bin/sh", "-c",
     '"$@"; printf "WORKER_EXIT=%s\\n" "$?"', "sh", "/usr/bin/python3", "-c", """
import os, threading
def worker():
    print("WORKER_OUTPUT_OK", flush=True)
    os._exit(17)
thread = threading.Thread(target=worker)
thread.start()
thread.join()
"""],
    capture_output=True, text=True, timeout=20,
)
assert "WORKER_EXIT=17" in result.stdout, (result.returncode, result.stdout, result.stderr)
assert "WORKER_OUTPUT_OK" in result.stdout, result.stdout
print("OK: worker output and thread-group exit status returned")
PY

echo "==> 6. Verifying futex timeout clocks inside iSH-ARM64..."
python3 - "$ISH_BIN" "$ROOTFS_DIR" <<'PY'
import subprocess
import sys

result = subprocess.run(
    [sys.argv[1], "-f", sys.argv[2], "/usr/bin/python3", "-c", """
import ctypes
import errno
import time

SYS_FUTEX = 98  # Linux aarch64
FUTEX_WAIT = 0
FUTEX_WAIT_BITSET = 9
FUTEX_PRIVATE_FLAG = 128
FUTEX_CLOCK_REALTIME = 256
FUTEX_BITSET_MATCH_ANY = 0xffffffff
WAIT_NS = 200_000_000
MIN_WAIT_NS = 100_000_000

class Timespec(ctypes.Structure):
    _fields_ = [("sec", ctypes.c_long), ("nsec", ctypes.c_long)]

syscall = ctypes.CDLL(None, use_errno=True).syscall
syscall.argtypes = (ctypes.c_long,)
syscall.restype = ctypes.c_long
word = ctypes.c_uint32(0)

def check_timeout(label, op, timeout_ns, minimum_ns):
    timeout = Timespec(*divmod(timeout_ns, 1_000_000_000))
    start = time.monotonic_ns()
    result = syscall(SYS_FUTEX, ctypes.byref(word), ctypes.c_long(op), ctypes.c_long(0),
                     ctypes.byref(timeout), ctypes.c_void_p(), ctypes.c_long(FUTEX_BITSET_MATCH_ANY))
    error = ctypes.get_errno()
    elapsed_ns = time.monotonic_ns() - start
    assert (result, error) == (-1, errno.ETIMEDOUT), (label, result, error)
    assert elapsed_ns >= minimum_ns, f"{label} expired early after {elapsed_ns / 1e6:.1f} ms"
    print(f"{label}: {elapsed_ns / 1e6:.1f} ms", flush=True)

private_bitset = FUTEX_WAIT_BITSET | FUTEX_PRIVATE_FLAG
check_timeout("monotonic (private)", private_bitset, time.monotonic_ns() + WAIT_NS, MIN_WAIT_NS)
check_timeout("monotonic (shared)", FUTEX_WAIT_BITSET, time.monotonic_ns() + WAIT_NS, MIN_WAIT_NS)
check_timeout("realtime", private_bitset | FUTEX_CLOCK_REALTIME, time.time_ns() + WAIT_NS, MIN_WAIT_NS)
check_timeout("relative", FUTEX_WAIT | FUTEX_PRIVATE_FLAG, WAIT_NS, MIN_WAIT_NS)
check_timeout("expired deadline", private_bitset, 0, 0)
print("FUTEX_TIMEOUT_CLOCKS_OK", flush=True)
"""],
    stdout=subprocess.PIPE, text=True, check=True, timeout=30,
)
print(result.stdout, end="")
assert "FUTEX_TIMEOUT_CLOCKS_OK" in result.stdout, result.stdout
PY
