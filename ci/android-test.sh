#!/usr/bin/env bash
# CI test of the `android` instance (ADR 0025): `podman-portable android start` runs redroid 15 as the container `android`
# inside its own engine, beside the default engine. Runs as a fresh user on a Linux runner, with gvisor-windows'
# android-probe scripts (stream, inside, media, restart, verify, split) unchanged.
#
# Env: EXE (podman-portable) PODMAN (stock podman client) DOCKER (docker CLI) P (android-probe dir) OUT (output dir)
#      MIN (minutes to wait for sys.boot_completed, default 10).
# Output: $OUT/gates.txt, one line per gate: `PASS|FAIL <gate> <detail>`; the workflow's last step decides which gates are
# required. The script never aborts early (except: no android engine, no gates after it) and always exits 0.
set -u
: "${EXE:?}" "${PODMAN:?}" "${DOCKER:?}" "${P:?}" "${OUT:?}"
MIN=${MIN:-10}
CN=android
ALPINE=mirror.gcr.io/library/alpine:3.20
PYIMG=mirror.gcr.io/library/python:3-alpine
APATH=/product/bin:/apex/com.android.runtime/bin:/apex/com.android.art/bin:/system_ext/bin:/system/bin:/system/xbin:/odm/bin:/vendor/bin:/vendor/xbin
SCRCPY=/tmp/scrcpy
D=$OUT/adb-diag
mkdir -p "$OUT/inside" "$D"
: > "$OUT/gates.txt"; : > "$OUT/timings.txt"

log() { echo "android-test: $*"; }
now() { date +%s; }
gate() { echo "$1 $2 ${3:-}" >> "$OUT/gates.txt"; log "gate $1 $2 ${3:-}"; }
timing() { echo "$1 $2" >> "$OUT/timings.txt"; log "$1 took $2 s"; }

# The android and default engines' sockets are only known after their start; pa/pd talk to them with the stock client.
ASOCK="" DSOCK=""
pa() { "$PODMAN" --url "$ASOCK" "$@"; }
pd() { "$PODMAN" --url "$DSOCK" "$@"; }
# the engine socket out of a `status` text: "docker:  DOCKER_HOST=unix://S"
socket_of() { sed -n 's/.*DOCKER_HOST=\(unix:[^ ]*\).*/\1/p' | head -1; }
# a command inside the redroid container
dx() { timeout "${DXT:-30}" docker exec -e PATH=$APATH "$CN" "$@"; }
prop() { dx /system/bin/getprop "$1" 2>/dev/null | tr -d '\r'; }

mem() { # what the engines' processes hold (as ci/linux-test.sh)
  log "MEMORY $1"
  ps -u "$(id -u)" -o rss=,comm= --sort=-rss | head -6 | awk '{printf "android-test: MEMORY   %-24s %6.0f MB\n", $2, $1/1024}'
  ps -u "$(id -u)" -o rss= | awk '{s+=$1} END {printf "android-test: MEMORY total %.0f MB over %d processes of this user\n", s/1024, NR}'
}

# wait_boot SECONDS: 0 once sys.boot_completed is 1 (BOOT_SECS = time waited), 1 on timeout or when the container is gone
BOOT_SECS=0
wait_boot() {
  local t0 v
  t0=$(now)
  while [ $(( $(now) - t0 )) -lt "$1" ]; do
    v=$(prop sys.boot_completed)
    BOOT_SECS=$(( $(now) - t0 ))
    [ "$v" = 1 ] && return 0
    docker inspect -f '{{.State.Running}}' "$CN" 2>/dev/null | grep -q true || { log "container not running while waiting for boot"; return 1; }
    sleep 3
  done
  return 1
}

# ---- shims (as the topology probe): the probe scripts call `docker`, and the host cannot reach the engine's bridge
mkdir -p /tmp/shim /tmp/shim-media /tmp/shim-verify
ln -sf "$DOCKER" /tmp/shim/docker; export PATH=/tmp/shim:$PATH
# media.sh reaches the container by its IP; the engine's bridge is inside the sandbox, so only the published port works
cat > /tmp/shim-media/docker <<SH
#!/bin/bash
case "\$*" in *IPAddress*) echo 127.0.0.1; exit 0;; esac
exec "$DOCKER" "\$@"
SH
# verify.sh runs a python listener on the bridge gateway; that gateway is inside the sandbox, so its `python3 -` script
# runs in a host-network container of the engine instead
cat > /tmp/shim-verify/python3 <<SH
#!/bin/bash
if [ "\$1" = - ]; then shift; exec "$DOCKER" run --rm -i --name vsrv --network host $PYIMG python3 - "\$@"; fi
exec /usr/bin/python3 "\$@"
SH
chmod +x /tmp/shim-media/docker /tmp/shim-verify/python3

STREAM_PID=""
stop_stream() { [ -n "$STREAM_PID" ] && { pkill -P "$STREAM_PID" 2>/dev/null; kill "$STREAM_PID" 2>/dev/null; }; STREAM_PID=""; return 0; }
cleanup() { stop_stream; jobs -p | xargs -r kill 2>/dev/null; return 0; }
trap cleanup EXIT

# ---------------------------------------------------------------- 1-2. start and sockets
step_start() {
  local t0 rc st
  log "android start"
  t0=$(now)
  "$EXE" android start --timeout 600 2>&1 | tee "$OUT/android-start.txt"; rc=${PIPESTATUS[0]}
  timing android-start $(( $(now) - t0 ))
  if [ "$rc" != 0 ]; then
    gate FAIL android-start "rc=$rc"
    "$EXE" android logs -n 200 2>&1 | tee "$OUT/android-logs-after-failed-start.txt"
    return 1
  fi
  gate PASS android-start "rc=0"
  st=$("$EXE" android status 2>&1); echo "$st" | tee "$OUT/android-status-1.txt"
  ASOCK=$(echo "$st" | socket_of)
  log "android socket: $ASOCK"
  [ -n "$ASOCK" ] || { log "no socket in android status"; return 1; }
  export DOCKER_HOST=$ASOCK   # the docker shim and the probe scripts talk to the android engine
  return 0
}

# ---------------------------------------------------------------- 3. the devices the launcher's spec creates
step_devices() {
  local o
  o=$(pa run --rm --privileged $ALPINE ls -l /dev/mapper/control /dev/loop0 /dev/loop63 2>&1); echo "$o" | tee "$OUT/devices.txt"
  if echo "$o" | grep -Eq '^c.* 10, +236 .*/dev/mapper/control' \
     && echo "$o" | grep -Eq '^b.* 7, +0 .*/dev/loop0$' \
     && echo "$o" | grep -Eq '^b.* 7, +63 .*/dev/loop63$'; then
    gate PASS android-devices "control c 10,236; loop0 b 7,0; loop63 b 7,63"
  else
    gate FAIL android-devices "$(echo "$o" | tr '\n' ' ' | cut -c1-300)"
  fi
}

# ---------------------------------------------------------------- 4-5. boot, kernel, status
step_boot() {
  local t0 k st rc
  t0=$(now)
  # as the probe: one long exec prints the gate files every second; split.py turns that into the files inside.sh also writes
  bash "$P/stream.sh" "$CN" "$OUT/stream.txt" & STREAM_PID=$!
  log "waiting up to $MIN min for sys.boot_completed"
  if wait_boot $((MIN * 60)); then
    BOOTED=1; gate PASS boot "sys.boot_completed=1 after $BOOT_SECS s of waiting"
  else
    BOOTED=0; gate FAIL boot "no sys.boot_completed within $MIN min (waited $BOOT_SECS s)"
  fi
  timing boot-wait "$(( $(now) - t0 ))"
  python3 "$P/split.py" "$OUT/stream.txt" "$OUT/inside" || true
  mem "android engine, container $( [ "$BOOTED" = 1 ] && echo booted || echo not booted )" | tee "$OUT/mem-android.txt"
  CID=$(pa inspect -f '{{.Id}}' "$CN" 2>/dev/null)   # kept to tell a restarted container from a recreated one
  k=$(dx /system/bin/uname -r 2>&1 | tr -d '\r')
  # runsc appends -gvisor to the release it reports
  if [ "$k" = 6.6.0-gvisor ]; then gate PASS android-kernel "uname -r: $k"; else gate FAIL android-kernel "uname -r: '$k' (want 6.6.0-gvisor)"; fi
  st=$("$EXE" android status 2>&1); rc=$?
  echo "$st" | tee "$OUT/android-status-2.txt"
  # the android: line of the status block is indented; the first line (podman-portable: android: running) is not
  if [ "$rc" = 0 ] && echo "$st" | grep -Eq '^ +android: .*boot completed: yes'; then
    gate PASS android-status "rc=0, boot completed: yes"
  else
    gate FAIL android-status "rc=$rc: $(echo "$st" | grep -E '^ +android:' | head -1)"
  fi
}

# ---------------------------------------------------------------- 6. Settings
step_settings() {
  local c=$OUT/inside/checks.txt am res
  bash "$P/inside.sh" "$CN" "$OUT/inside"
  am=$(grep -m1 '^am start: ' "$c" 2>/dev/null); res=$(grep -m1 '^resumed: ' "$c" 2>/dev/null)
  # as the probe's gate: am start -W answers Status: ok and Settings is the (top) resumed activity
  if echo "$am" | grep -q 'Status: ok' && echo "$res" | grep -qi 'com.android.settings'; then
    gate PASS settings "$am; $res"
  else
    gate FAIL settings "$am; $res"
  fi
}

# ---------------------------------------------------------------- 7. adb diagnostics
# Evidence for why adb through the published port 127.0.0.1:5555 stays offline: where the connection breaks (host NAT hop,
# the engine's network, adbd itself). Only adb-published is a gate; every block is bounded by timeouts.
ensure_scrcpy() { # scrcpy v3.1 static build, as media.sh; it bundles adb
  [ -x "$SCRCPY/scrcpy" ] || { mkdir -p "$SCRCPY"; curl -sL https://github.com/Genymobile/scrcpy/releases/download/v3.1/scrcpy-linux-x86_64-v3.1.tar.gz | tar -xz -C "$SCRCPY" --strip-components=1; }
}
A=$SCRCPY/adb
# adbt TIMEOUT ARGS...: adb with protocol tracing on the client side, trace appended to the block's trace file
adbt() { local t=$1; shift; ADB_TRACE=all timeout "$t" "$A" "$@" 2>>"$D/client-trace-$TRACE.txt"; }
# adb_try TARGET: connect, wait for `device`, list, shell echo; prints what it sees; sets ADB_OK=1 when both worked
ADB_OK=0
adb_try() {
  local tgt=$1 i devs out
  ADB_OK=0
  echo "## adb connect $tgt"; adbt 30 connect "$tgt"
  for i in 1 2 3 4 5 6 7 8; do
    devs=$(adbt 10 devices); echo "$devs" | grep -Eq "^${tgt//./\\.}[[:space:]]+device" && break
    sleep 2
  done
  echo "## adb devices (after $i tries)"; echo "$devs"
  echo "## adb devices -l"; adbt 10 devices -l
  echo "## adb -s $tgt shell echo ok"
  out=$(adbt 20 -s "$tgt" shell echo ok 2>&1 | tr -d '\r'); echo "$out"
  echo "$devs" | grep -Eq "^${tgt//./\\.}[[:space:]]+device" && [ "$out" = ok ] && ADB_OK=1
}

adb_diag_host() { # a. the host through the published port (the product path)
  local o=$D/a-host.txt srv
  ensure_scrcpy; TRACE=a
  {
    echo "## the host's adb: $("$A" version | head -1)"
    "$A" kill-server
    # a foreground server with full tracing: its log shows what the host side sees of the device
    ADB_TRACE=all timeout 150 "$A" server nodaemon > "$D/a-adb-server-trace.txt" 2>&1 & srv=$!
    sleep 2
    adb_try 127.0.0.1:5555
    echo "## inside the container: sockets (ss -tnp, else netstat -tnp) while the host's adb is connected"
    DXT=20 dx /system/bin/sh -c 'ss -tnp 2>&1 || netstat -tnp 2>&1'
    echo "## inside the container: logcat -d -s adbd"
    DXT=30 dx logcat -d -s adbd 2>&1 | tail -60
    echo "## adb devices once more, after the above"; adbt 10 devices -l
    "$A" kill-server; kill "$srv" 2>/dev/null
  } > "$o" 2>&1
  cat "$o"
  if [ "$ADB_OK" = 1 ]; then gate PASS adb-published "127.0.0.1:5555 is a device and the shell echoes ok"
  else gate FAIL adb-published "see adb-diag/a-host.txt: $(grep -m1 -E '^127\.0\.0\.1:5555' "$o" || echo 'not listed')"; fi
}

ADB_PROBE='apk add -q android-tools 2>&1 | tail -3
for tgt in $TARGETS; do
  echo "## target $tgt"
  timeout 20 adb connect $tgt
  i=0; while [ $i -lt 5 ]; do adb devices | grep -q "^$tgt[[:space:]]*device" && break; i=$((i+1)); sleep 2; done
  adb devices -l
  echo "shell: $(timeout 20 adb -s $tgt shell echo ok 2>&1)"
  adb disconnect $tgt >/dev/null 2>&1
done
adb kill-server'

adb_diag_engine() { # b. adb from inside the engine, no host NAT hop in between
  local o=$D/b-engine.txt
  {
    echo "container IP: $CIP"
    echo "######## b1: --network host in the engine: published port and container IP"
    timeout 300 "$PODMAN" --url "$ASOCK" run --rm --network host -e "TARGETS=127.0.0.1:5555 $CIP:5555" $ALPINE sh -c "$ADB_PROBE" 2>&1
    echo "######## b2: a container on the default bridge network: container IP"
    timeout 300 "$PODMAN" --url "$ASOCK" run --rm -e "TARGETS=$CIP:5555" $ALPINE sh -c "$ADB_PROBE" 2>&1
  } > "$o" 2>&1
  cat "$o"
}

adb_diag_network() { # c. the engine's network configuration and the host's listeners
  local o=$D/c-network.txt
  {
    echo "######## engine network namespace (privileged, host network): listeners, nftables, iptables"
    timeout 300 "$PODMAN" --url "$ASOCK" run --rm --privileged --network host $ALPINE sh -c '
      apk add -q nftables iptables iproute2 2>&1 | tail -3
      echo "## ss -ltnp"; ss -ltnp 2>&1
      echo "## ip addr"; ip addr 2>&1; echo "## ip route"; ip route 2>&1
      echo "## nft list ruleset"; nft list ruleset 2>&1
      echo "## iptables-save"; iptables-save 2>&1' 2>&1
    echo "######## podman port $CN"; pa port "$CN" 2>&1
    echo "######## podman info: network backend lines"; pa info 2>&1 | grep -i -B1 -A8 -E 'networkBackend' | head -40
    echo "######## podman info --format json: host fields about the network"
    pa info --format json 2>&1 | python3 -c 'import json,sys
d = json.load(sys.stdin).get("host", {})
print(json.dumps({k: v for k, v in d.items() if "etwork" in k or "irewall" in k}, indent=1))' 2>&1
    echo "######## containers.conf as the engine sees it (firewall_driver)"
    timeout 120 "$PODMAN" --url "$ASOCK" run --rm --privileged --pid host $ALPINE nsenter -t 1 -m -- sh -c '
      ls -l /etc/containers /etc/containers/containers.conf.d /usr/share/containers 2>&1
      for f in /etc/containers/containers.conf /usr/share/containers/containers.conf /etc/containers/containers.conf.d/*; do
        echo "## $f"; cat "$f" 2>&1; done
      echo "## grep firewall_driver"; grep -rn firewall_driver /etc/containers /usr/share/containers 2>&1' 2>&1
    echo "######## host: ss -ltnp"; ss -ltnp 2>&1
  } > "$o" 2>&1
  cat "$o"
}

# a TCP echo server: sends HELLO on accept, then echoes everything
ECHO_SRV='import socket, sys, threading
def serve(c):
    c.sendall(b"HELLO\n")
    while True:
        b = c.recv(65536)
        if not b: break
        c.sendall(b)
    c.close()
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("0.0.0.0", int(sys.argv[1]))); s.listen(8)
while True:
    c, _ = s.accept(); threading.Thread(target=serve, args=(c,), daemon=True).start()'
# a TCP forwarder: LISTEN_PORT -> HOST PORT
FWD_SRV='import socket, sys, threading
lp, host, port = int(sys.argv[1]), sys.argv[2], int(sys.argv[3])
def pipe(a, b):
    try:
        while True:
            d = a.recv(65536)
            if not d: break
            b.sendall(d)
    except OSError: pass
    try: b.shutdown(socket.SHUT_WR)
    except OSError: pass
def handle(c):
    try: u = socket.create_connection((host, port), timeout=10)
    except OSError as e:
        print("connect failed:", e, flush=True); c.close(); return
    u.settimeout(None)
    threading.Thread(target=pipe, args=(c, u), daemon=True).start(); pipe(u, c)
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("0.0.0.0", lp)); s.listen(8)
while True:
    c, _ = s.accept(); threading.Thread(target=handle, args=(c,), daemon=True).start()'
cat > /tmp/echo-client.py <<'PY'
import socket, sys
port, n = int(sys.argv[1]), 65536
banner, got = False, 0
try:
    s = socket.create_connection(("127.0.0.1", port), timeout=5)
    try: banner = s.recv(6) == b"HELLO\n"
    except OSError: pass
    s.settimeout(10); s.sendall(b"x" * n)
    try:
        while got < n:
            b = s.recv(65536)
            if not b: break
            got += len(b)
    except OSError: pass
except OSError as e:
    print("port %d: connect failed: %s" % (port, e))
print("port %d: banner %s, echoed %d of %d bytes" % (port, "yes" if banner else "no", got, n))
PY

adb_diag_control() { # d. no adb at all: does a published TCP port carry data from the host (127.0.0.1-bound and 0.0.0.0-bound)?
  local o=$D/d-echo.txt
  {
    pa run -d --name diag-echo-1 -p 127.0.0.1:7001:7000 $PYIMG python3 -c "$ECHO_SRV" 7000 2>&1
    pa run -d --name diag-echo-2 -p 7002:7000 $PYIMG python3 -c "$ECHO_SRV" 7000 2>&1
    sleep 3
    echo "## host listeners for 7001/7002 (which host address each is bound on)"; ss -ltn 2>&1 | grep -E 'State|:700[12] '
    for p in 7001 7002; do timeout 40 python3 /tmp/echo-client.py $p 2>&1; done
  } > "$o" 2>&1
  cat "$o"
}

# The same echo control in the default engine of this build (no android flags), from the host and from the engine's own
# loopback: tells a published-port fault of this gvisor-windows ref from one of the android instance's flags. Not required.
published_control() {
  local o=$D/f-default-echo.txt r
  {
    pd run -d --name diag-echo-3 -p 127.0.0.1:7003:7000 $PYIMG python3 -c "$ECHO_SRV" 7000 2>&1
    pd run -d --name diag-echo-4 -p 7004:7000 $PYIMG python3 -c "$ECHO_SRV" 7000 2>&1
    sleep 3
    for p in 7003 7004; do timeout 40 python3 /tmp/echo-client.py $p 2>&1; done
    # the engines see no host folder (no share), so the client script goes in on stdin
    echo "## from the default engine's loopback (host-network container): 7004"
    timeout 60 "$PODMAN" --url "$DSOCK" run --rm -i --network host $PYIMG python3 - 7004 < /tmp/echo-client.py 2>&1
    echo "## from the android engine's loopback (host-network container): a fresh 0.0.0.0-bound echo on 7005"
    pa run -d --name diag-echo-5 -p 7005:7000 $PYIMG python3 -c "$ECHO_SRV" 7000 2>&1; sleep 3
    timeout 60 "$PODMAN" --url "$ASOCK" run --rm -i --network host $PYIMG python3 - 7005 < /tmp/echo-client.py 2>&1
    pd rm -f diag-echo-3 diag-echo-4 >/dev/null 2>&1; pa rm -f diag-echo-5 >/dev/null 2>&1
  } > "$o" 2>&1
  cat "$o"
  r=$(grep -E '^port 700[34]:' "$o" | tr '\n' ' ')
  if grep -q '^port 7004: banner yes, echoed 65536' "$o"; then gate PASS default-published-port "$r"; else gate FAIL default-published-port "$r"; fi
}

adb_diag_forward() { # e. adb through a 0.0.0.0-bound published port (a forwarder container to the container IP)
  local o=$D/e-forward.txt
  TRACE=e
  {
    pa run -d --name diag-fwd -p 5556:5556 $PYIMG python3 -c "$FWD_SRV" 5556 "$CIP" 5555 2>&1
    sleep 3
    "$A" kill-server
    adb_try 127.0.0.1:5556
    echo "## forwarder log"; pa logs diag-fwd 2>&1 | tail -20
    "$A" kill-server
  } > "$o" 2>&1
  cat "$o"
}

step_adb_diag() {
  CIP=$(pa inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$CN" 2>/dev/null)
  log "adb diagnostics (container IP $CIP)"
  adb_diag_host
  adb_diag_engine
  adb_diag_network
  adb_diag_control
  adb_diag_forward
  "$A" kill-server 2>/dev/null
  pa rm -f diag-echo-1 diag-echo-2 diag-fwd >/dev/null 2>&1
}

# ---------------------------------------------------------------- 8. media, 9. restart, 10. verify
step_media() {
  local n
  PATH=/tmp/shim-media:$PATH bash "$P/media.sh" "$CN" "$OUT/media" "$OUT/inside"
  n=$(sed -n 's/^scrcpy mp4: .*, \([0-9][0-9]*\) frames.*/\1/p' "$OUT/media/gates.txt" 2>/dev/null)
  if [ "${n:-0}" -gt 0 ]; then gate PASS scrcpy-frames "$n frames"; else gate FAIL scrcpy-frames "$(grep -m1 '^scrcpy mp4' "$OUT/media/gates.txt" 2>/dev/null)"; fi
}

# restart.sh's own verdict also requires a new boot_progress_ams_ready line, counted in the logcat events buffer; that ring
# buffer wraps over a long run, so the count can read 0 before and after a good restart (pp 53011509287, 53093362392).
# The gate judges from its evidence lines instead: system_server came back under a new pid that stayed up 30 s,
# start_count went up, Settings starts (am start Status ok) and no new fatal exception in the system process.
step_restart() {
  local G=$OUT/restart/gates.txt first ss killed now sc0 sc1 am fat why=""
  bash "$P/restart.sh" "$CN" "$OUT/restart"
  first=$(head -1 "$G" 2>/dev/null)
  [ -n "$first" ] || { gate FAIL restart "no gates.txt"; return; }
  ss=$(grep -m1 '^system_server:' "$G"); am=$(grep -m1 '^am start:' "$G"); fat=$(grep -m1 '^new fatal' "$G")
  killed=$(echo "$ss" | sed -n 's/.*killed \([0-9]*\).*/\1/p'); now=$(echo "$ss" | sed -n 's/.*now \([0-9]*\).*/\1/p')
  read -r sc0 sc1 <<< "$(grep -m1 '^start_count:' "$G" | sed -n 's/^start_count: \([0-9]*\) -> \([0-9]*\).*/\1 \2/p')"
  echo "$ss" | grep -q 'stable 30 s: yes' || why="$why no stable pid;"
  { [ -n "$now" ] && [ "$now" != "$killed" ]; } || why="$why no new pid (killed '$killed', now '$now');"
  [ "${sc1:-0}" -gt "${sc0:-0}" ] 2>/dev/null || why="$why start_count '$sc0' -> '$sc1';"
  echo "$am" | grep -q 'Status: ok' || why="$why ${am:-no am start line};"
  echo "$fat" | grep -q '^new fatal in system process: 0;' || why="$why ${fat:-no fatal line};"
  if [ -z "$why" ]; then gate PASS restart "new pid $now stable, start_count $sc0 -> $sc1, am start ok, no new fatal (restart.sh: $first)"
  else gate FAIL restart "$why (restart.sh: $first)"; fi
}

# has Android a default network? dumpsys names the active default network; a default route on eth0 is the fallback after 90 s
has_network() {
  dx /system/bin/sh -c 'dumpsys connectivity 2>/dev/null | grep -Eq "Active default network: [0-9]+"' && return 0
  [ "$1" -ge 90 ] && dx /system/bin/sh -c 'ip route show table all | grep -Eq "^default .* dev eth0"'
}

step_verify() {
  local t0 up p
  t0=$(now); up=no
  while [ $(( $(now) - t0 )) -lt 180 ]; do
    DXT=60 has_network $(( $(now) - t0 )) && { up=yes; break; }
    sleep 5
  done
  timing network-after-restart "$(( $(now) - t0 ))"; log "default network up: $up"
  PATH=/tmp/shim-verify:$PATH bash "$P/verify.sh" "$CN" "$OUT/inside"
  docker rm -f vsrv >/dev/null 2>&1
  p=$(grep -c -E '^[a-z-]+: PASS' "$OUT/inside/verify.txt" 2>/dev/null)
  if [ "${p:-0}" = 6 ] && ! grep -q ': FAIL' "$OUT/inside/verify.txt"; then gate PASS verify "6 of 6 checks PASS (network up: $up after $(( $(now) - t0 )) s)"
  else gate FAIL verify "$p of 6 PASS (network up: $up): $(grep -E ': FAIL' "$OUT/inside/verify.txt" 2>/dev/null | cut -c1-120 | tr '\n' ' ')"; fi
}

skip_gates() { local g; for g in "$@"; do gate FAIL "$g" "skipped: not booted"; done; }

# ---------------------------------------------------------------- 11. the default engine beside it
step_default() {
  local st rc k o
  "$EXE" start 2>&1 | tee "$OUT/default-start.txt"; rc=${PIPESTATUS[0]}
  if [ "$rc" != 0 ]; then gate FAIL default-start "rc=$rc"; else gate PASS default-start "rc=0"; fi
  st=$("$EXE" status 2>&1); echo "$st" | tee "$OUT/status-both.txt"
  DSOCK=$(echo "$st" | socket_of); log "default socket: $DSOCK"
  [ "$rc" = 0 ] && [ -n "$DSOCK" ] || { gate FAIL default-kernel "no default engine"; gate FAIL default-no-android-devices "no default engine"; }
  if [ -n "$DSOCK" ]; then
    k=$(pd run --rm $ALPINE uname -r 2>&1 | tr -d '\r' | tail -1)
    if [ "$k" = 4.19.0-gvisor ]; then gate PASS default-kernel "uname -r: $k"; else gate FAIL default-kernel "uname -r: '$k' (want 4.19.0-gvisor)"; fi
    o=$(pd run --rm --privileged $ALPINE sh -c 'for p in /dev/binder* /dev/hwbinder /dev/vndbinder /dev/binderfs /dev/mapper/control /dev/loop0; do [ -e "$p" ] && echo "FOUND $p"; done; echo checked' 2>&1)
    echo "$o" > "$OUT/default-devices.txt"
    if echo "$o" | grep -qx checked && ! echo "$o" | grep -q FOUND; then gate PASS default-no-android-devices "none of binder*, mapper/control, loop0"
    else gate FAIL default-no-android-devices "$(echo "$o" | tr '\n' ' ' | cut -c1-200)"; fi
  fi
  [ -n "$DSOCK" ] && published_control
  mem "both engines running" | tee "$OUT/mem-both.txt"
  # side by side: both engines answer and a container runs in default while Android keeps running
  local s_rc a_rc c w
  st=$("$EXE" status 2>&1); s_rc=$?
  "$EXE" android status > "$OUT/android-status-3.txt" 2>&1; a_rc=$?
  c=$(pd run --rm $ALPINE echo side 2>&1 | tail -1); w=$(prop sys.boot_completed)
  if [ "$s_rc" = 0 ] && [ "$a_rc" = 0 ] && echo "$st" | grep -q '^podman-portable: android: running' && [ "$c" = side ] && [ "$w" = 1 ]; then
    gate PASS side-by-side "status rc 0 with the android line; android status rc 0; default ran a container; boot_completed=$w"
  else
    gate FAIL side-by-side "status rc=$s_rc android-line=$(echo "$st" | grep -c '^podman-portable: android: running') android status rc=$a_rc default container='$c' boot_completed='$w'"
  fi
}

# ---------------------------------------------------------------- 12-14. stop, uninstall, restart
step_lifecycle() {
  local o rc
  docker logs "$CN" > "$OUT/docker-logs.txt" 2>&1 || true
  stop_stream
  "$EXE" stop 2>&1 | tee "$OUT/stop-default.txt"
  o=$("$EXE" uninstall </dev/null 2>&1); rc=$?; echo "$o" | tee "$OUT/uninstall.txt"
  if [ "$rc" != 0 ] && echo "$o" | grep -qi android; then gate PASS uninstall-refuses "rc=$rc, mentions android"
  else gate FAIL uninstall-refuses "rc=$rc: $(echo "$o" | head -2 | tr '\n' ' ' | cut -c1-200)"; fi

  "$EXE" android stop 2>&1 | tee "$OUT/android-stop.txt"; rc=${PIPESTATUS[0]}
  "$EXE" android status > "$OUT/android-status-stopped.txt" 2>&1; local src=$?
  if [ "$rc" = 0 ] && [ "$src" = 1 ]; then gate PASS android-stop "stop rc=0, status rc=1"
  else gate FAIL android-stop "stop rc=$rc, status rc=$src (want 0 and 1)"; fi

  local t0 cid2 booted
  t0=$(now)
  "$EXE" android start --timeout 600 2>&1 | tee "$OUT/android-restart.txt"; rc=${PIPESTATUS[0]}
  timing android-restart-start $(( $(now) - t0 ))
  if [ "$rc" != 0 ]; then gate FAIL android-restart "start rc=$rc"; return; fi
  cid2=$(pa inspect -f '{{.Id}}' "$CN" 2>/dev/null)
  if wait_boot $((MIN * 60)); then booted="booted after $BOOT_SECS s"; else booted=""; fi
  timing android-restart-boot "$BOOT_SECS"
  docker logs "$CN" > "$OUT/docker-logs-restart.txt" 2>&1 || true
  if [ -n "$booted" ] && [ -n "$CID" ] && [ "$cid2" = "$CID" ]; then gate PASS android-restart "same container ($booted)"
  else gate FAIL android-restart "${booted:-no boot within $MIN min}; container id before ${CID:0:12} after ${cid2:0:12}"; fi
  "$EXE" android stop 2>&1 | tee -a "$OUT/android-stop.txt"
}

# ---------------------------------------------------------------- 15-16. the data volume: pin change, reset
OLDREF=docker.io/redroid/redroid:15.0.0_64only-250627   # the pin's tag without its digest: a different image name, same image
step_data_volume() {
  local t0 rc o marker after img
  # 15. a container made from another image name is recreated by the next start; /data (volume android-data) survives
  "$EXE" android start --timeout 600 2>&1 | tee "$OUT/android-data-start.txt"; rc=${PIPESTATUS[0]}
  if [ "$rc" != 0 ] || ! wait_boot $((MIN * 60)); then gate FAIL pin-recreate-keeps-data "no boot before the marker (start rc=$rc)"; else
    marker=$(dx /system/bin/sh -c 'echo pp-$RANDOM > /data/local/tmp/pp-marker; cat /data/local/tmp/pp-marker' | tr -d '\r')
    log "marker written: $marker"
    pa rm -f "$CN" >/dev/null 2>&1
    pa run -d --name "$CN" --privileged --restart unless-stopped -p 127.0.0.1:5555:5555 -v android-data:/data "$OLDREF" \
      androidboot.redroid_gpu_mode=guest androidboot.use_memfd=true 2>&1 | tail -3
    t0=$(now)
    o=$("$EXE" android start --timeout 600 2>&1); rc=$?; echo "$o" | tee "$OUT/android-recreate.txt"
    img=$(pa inspect -f '{{.ImageName}}' "$CN" 2>/dev/null)
    if wait_boot $((MIN * 60)); then after=$(dx /system/bin/sh -c 'cat /data/local/tmp/pp-marker' 2>/dev/null | tr -d '\r'); else after="(no boot)"; fi
    timing pin-recreate "$(( $(now) - t0 ))"
    if [ "$rc" = 0 ] && echo "$o" | grep -q recreating && echo "$img" | grep -q '@sha256:b51bde9c' && [ -n "$marker" ] && [ "$after" = "$marker" ]; then
      gate PASS pin-recreate-keeps-data "recreated to the pin; marker $marker kept"
    else
      gate FAIL pin-recreate-keeps-data "rc=$rc recreating=$(echo "$o" | grep -c recreating) image=$img marker='$marker' after='$after'"
    fi
  fi

  # 16. android reset: refuses without --yes and a terminal, then deletes container and volume
  local rc1 rc2 vol1 vol2 cabs
  "$EXE" android reset < /dev/null > "$OUT/android-reset-refused.txt" 2>&1; rc1=$?
  pa volume exists android-data; vol1=$?
  "$EXE" android reset --yes 2>&1 | tee "$OUT/android-reset.txt"; rc2=${PIPESTATUS[0]}
  pa volume exists android-data; vol2=$?
  pa container exists "$CN"; cabs=$?
  rc=0
  "$EXE" android start --timeout 600 2>&1 | tee "$OUT/android-after-reset.txt"; rc=${PIPESTATUS[0]}
  if [ "$rc" = 0 ] && wait_boot $((MIN * 60)); then
    dx /system/bin/sh -c 'test -e /data/local/tmp/pp-marker'; after=$?
  else after="no boot (rc=$rc)"; fi
  if [ "$rc1" != 0 ] && [ "$vol1" = 0 ] && [ "$rc2" = 0 ] && [ "$vol2" = 1 ] && [ "$cabs" = 1 ] && [ "$after" = 1 ]; then
    gate PASS reset-empties "refused without --yes (rc=$rc1); reset rc=0 removed volume and container; marker gone after a fresh start"
  else
    gate FAIL reset-empties "refused rc=$rc1 volume-before=$vol1 reset rc=$rc2 volume-after=$vol2 container-exists=$cabs marker-test=$after (want !=0 0 0 1 1 1)"
  fi
  "$EXE" android stop 2>&1 | tee -a "$OUT/android-stop.txt"
}

# ---------------------------------------------------------------- main
BOOTED=0 CID="" CIP=""
if step_start; then
  step_devices
  step_boot
  if [ "$BOOTED" = 1 ]; then
    step_settings
    step_adb_diag
    step_media
    step_restart
    step_verify
  else
    skip_gates settings adb-published scrcpy-frames restart verify
  fi
  step_default
  step_lifecycle
  step_data_volume
fi
# whatever is still running (a failed step may have left an engine up); the run is judged on gates.txt
cleanup
"$EXE" stop >/dev/null 2>&1; "$EXE" android stop >/dev/null 2>&1
log "done: $(grep -c '^PASS' "$OUT/gates.txt") PASS, $(grep -c '^FAIL' "$OUT/gates.txt") FAIL"
exit 0
