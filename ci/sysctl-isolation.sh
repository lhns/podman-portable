#!/usr/bin/env bash
# Isolation probe: a privileged container on the bridge network writes network sysctls in its own network namespace
# (as redroid's netd writes ip_forward=0 at start). On Linux that changes only the container's namespace. The engine must
# keep its own values, keep forwarding, and a published port must still carry data from the host.
# Runs as a fresh user with the default engine (ci.yml, job isolation-linux). Env: EXE (launcher) PODMAN (stock podman client) OUT (output dir).
# Writes $OUT/gates.txt (PASS|FAIL <gate> <detail>); always exits 0, the workflow judges the gates.
set -u
: "${EXE:?}" "${PODMAN:?}" "${OUT:?}"
ALPINE=mirror.gcr.io/library/alpine:3.20
PYIMG=mirror.gcr.io/library/python:3-alpine
# sysctls gVisor keeps per network stack; ip_forward and route_localnet are the ones the probe flips
FWD=/proc/sys/net/ipv4/ip_forward
RLN=/proc/sys/net/ipv4/conf/all/route_localnet
mkdir -p "$OUT"; : > "$OUT/gates.txt"
log() { echo "sysctl-isolation: $*"; }
gate() { echo "$1 $2 ${3:-}" >> "$OUT/gates.txt"; log "gate $1 $2 ${3:-}"; }

"$EXE" start 2>&1 | tee "$OUT/start.txt"
SOCK=$("$EXE" status 2>&1 | sed -n 's/.*DOCKER_HOST=\(unix:[^ ]*\).*/\1/p' | head -1)
[ -n "$SOCK" ] || { gate FAIL engine-start "no socket in status"; exit 0; }
p() { timeout 300 "$PODMAN" --url "$SOCK" "$@"; }

# the engine's own values: a host-network container shares the engine's network namespace
engine_vals() { p run --rm --network host $ALPINE sh -c "echo \$(cat $FWD) \$(cat $RLN)" 2>&1 | tail -1; }

# a TCP echo server: HELLO on accept, then echo
ECHO_SRV='import socket, sys, threading
def serve(c):
    c.sendall(b"HELLO\n")
    while True:
        b = c.recv(65536)
        if not b: break
        c.sendall(b)
    c.close()
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("0.0.0.0", 7000)); s.listen(8)
while True:
    c, _ = s.accept(); threading.Thread(target=serve, args=(c,), daemon=True).start()'
# echo_ok PORT: from the host, banner and 64 KiB back
echo_ok() {
  timeout 30 python3 - "$1" <<'PY'
import socket, sys
n, got, banner = 65536, 0, False
try:
    s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=5)
    banner = s.recv(6) == b"HELLO\n"
    s.settimeout(10); s.sendall(b"x" * n)
    while got < n:
        b = s.recv(65536)
        if not b: break
        got += len(b)
except OSError as e:
    print("error:", e)
print("banner %s, echoed %d of %d" % ("yes" if banner else "no", got, n))
sys.exit(0 if banner and got == n else 1)
PY
}

log "1. baseline"
# netavark sets the engine's ip_forward=1 when it sets up the first bridge container, so the baseline comes after that
p run -d --name echo1 -p 7010:7000 $PYIMG python3 -c "$ECHO_SRV" >/dev/null 2>&1; sleep 3
if o=$(echo_ok 7010); then gate PASS baseline-published "7010: $o"; else gate FAIL baseline-published "7010: $o"; fi
base=$(engine_vals); log "engine ip_forward route_localnet: $base"
read -r fwd0 rln0 <<< "$base"
[ "$fwd0" = 1 ] || log "note: the engine's ip_forward is '$fwd0' with a bridge container up (netavark sets 1)"

log "2. a privileged bridge container writes its own sysctls (ip_forward=0, route_localnet inverted)"
rlnw=$([ "$rln0" = 1 ] && echo 0 || echo 1)
p run -d --name writer --privileged $ALPINE sh -c "echo 0 > $FWD; echo $rlnw > $RLN; sleep 3600" >/dev/null 2>&1; sleep 3
own=$(p exec writer sh -c "echo \$(cat $FWD) \$(cat $RLN)" 2>&1 | tail -1)
if [ "$own" = "0 $rlnw" ]; then gate PASS own-view "container reads back its writes: $own"
else gate FAIL own-view "container reads '$own', wrote '0 $rlnw'"; fi

log "3. the engine's values after the write"
after=$(engine_vals)
if [ "$after" = "$base" ]; then gate PASS engine-unchanged "engine ip_forward route_localnet: $after"
else gate FAIL engine-unchanged "engine was '$base', now '$after'"; fi

log "4. published ports after the write: the running one and a new one"
if o=$(echo_ok 7010); then gate PASS published-after-write "7010: $o"; else gate FAIL published-after-write "7010: $o"; fi
p run -d --name echo2 -p 7011:7000 $PYIMG python3 -c "$ECHO_SRV" >/dev/null 2>&1; sleep 3
if o=$(echo_ok 7011); then gate PASS new-published-after-write "7011: $o"; else gate FAIL new-published-after-write "7011: $o"; fi

p rm -f writer echo1 echo2 >/dev/null 2>&1
"$EXE" stop >/dev/null 2>&1
exit 0
