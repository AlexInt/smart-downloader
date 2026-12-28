#!/usr/bin/env bash
set -euo pipefail
repo="$(cd "$(dirname "$0")/../../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/sd-media-limits-XXXXXXXX")"
pid=""
trap '[[ -z "$pid" ]] || kill "$pid" 2>/dev/null || true; rm -rf "$work"' EXIT
export SMARTDOWNLOADER_DIR="$work/fixtures"
mkdir -p "$SMARTDOWNLOADER_DIR"
printf 'synthetic-data' > "$SMARTDOWNLOADER_DIR/sample.ts"
swiftc "$repo/iOS/SmartDownloader/Infra/LocalMediaServer.swift" "$repo/iOS/smoke/local-media-limits/main.swift" -o "$work/server"
"$work/server" >"$work/server.log" 2>&1 &
pid=$!
for i in $(seq 1 60); do
  grep -q TEST_PORT= "$work/server.log" && break
  sleep 0.1
done
port="$(sed -n 's/^TEST_PORT=//p' "$work/server.log" | tail -1)"
test "$port" -gt 0
python3 - "$port" <<'PY'
import socket, sys, time
port = int(sys.argv[1])
def connect():
    return socket.create_connection(('127.0.0.1', port), timeout=2)
def read_all(sock):
    out = b''
    try:
        while True:
            data = sock.recv(8192)
            if not data: break
            out += data
    except ConnectionResetError:
        pass
    return out
def get():
    with connect() as sock:
        sock.sendall(b'GET /sample.ts HTTP/1.1\r\nHost: localhost\r\nRange: bytes=2-5\r\n\r\n')
        data = read_all(sock)
        assert b'206 Partial Content' in data and data.endswith(b'nthe'), data
get()
with connect() as sock:
    sock.sendall(b'GET /sample.ts HTTP/1.1\r\nX: ' + b'a' * 40000)
    assert read_all(sock) == b'', 'oversized request was not disconnected'
get()
sockets = [connect() for _ in range(32)]
try:
    time.sleep(0.5)
    with connect() as extra:
        try: extra.sendall(b'GET /sample.ts HTTP/1.1\r\n\r\n')
        except (BrokenPipeError, ConnectionResetError): pass
        assert read_all(extra) == b'', 'connection cap not enforced'
    # Header timeout closes idle sockets, then valid playback can connect.
    sockets[0].settimeout(12)
    assert read_all(sockets[0]) == b'', 'incomplete request was not closed'
finally:
    for sock in sockets: sock.close()
time.sleep(0.3)
get()
print('PASS local media Range, oversized header, 32 connection cap, idle timeout and recovery')
PY
