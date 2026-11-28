#!/usr/bin/env bash
# Run as root on a fresh runner (see the isolation-linux job): two unprivileged users each start an engine; neither can reach the
# other's socket or data folder, each has its own socket (with $XDG_RUNTIME_DIR and, in a second round, without it), and no host
# TCP port answers the Podman API.
# Env: EXE (the launcher)
set -u
: "${EXE:?}"
failed=0
bad() { echo "isolation: FAIL: $*"; failed=1; }
ok() { echo "isolation: ok: $*"; }
step() { echo "isolation: --- $*"; }
PATHV=/usr/local/bin:/usr/bin:/bin

sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0 >/dev/null
for u in ia ib; do
  useradd -m -s /bin/bash "$u"
  install -d -o "$u" -g "$u" -m700 "/run/user/$(id -u "$u")"
  chmod 755 "/home/$u"   # worst case: world-readable homes; only the launcher's own modes may protect the engine
done

# as USER XDG -- cmd...: XDG empty means $XDG_RUNTIME_DIR is unset
as() { local u=$1 x=$2; shift 3
  if [ -n "$x" ]; then sudo -u "$u" -H env -i HOME="/home/$u" USER="$u" LOGNAME="$u" "XDG_RUNTIME_DIR=$x" PATH=$PATHV "$@"
  else sudo -u "$u" -H env -i HOME="/home/$u" USER="$u" LOGNAME="$u" PATH=$PATHV "$@"; fi; }
sockof() { sed -n 's/.*DOCKER_HOST=unix:\/\/\([^ ]*\).*/\1/p' | head -1; }
# One request over a unix socket as USER: prints the body, or the errno name when the connect fails.
probe() { local u=$1 sock=$2
  as "$u" "" -- python3 - "$sock" <<'PY'
import socket, sys, errno
s = socket.socket(socket.AF_UNIX); s.settimeout(5)
try:
    s.connect(sys.argv[1])
except OSError as e:
    print(errno.errorcode.get(e.errno, e.errno)); sys.exit(3)
s.sendall(b"GET /_ping HTTP/1.0\r\n\r\n")
d = b""
while True:
    c = s.recv(4096)
    if not c: break
    d += c
print(d.split(b"\r\n\r\n", 1)[-1].decode().strip())
PY
}

round() { local label=$1 xa=$2 xb=$3
  step "round: $label"
  as ia "$xa" -- "$EXE" start || bad "$label: A start"
  as ib "$xb" -- "$EXE" start || bad "$label: B start"
  sa=$(as ia "$xa" -- "$EXE" status | sockof); sb=$(as ib "$xb" -- "$EXE" status | sockof)
  echo "isolation: A socket $sa"; echo "isolation: B socket $sb"
  [ -n "$sa" ] && [ -n "$sb" ] || { bad "$label: status prints no socket"; return; }
  [ "$sa" != "$sb" ] && ok "$label: separate sockets" || bad "$label: A and B share the socket $sa"
  [ "$(probe ia "$sa")" = OK ] && ok "$label: A answers on its socket" || bad "$label: A's own socket does not answer"
  [ "$(probe ib "$sb")" = OK ] && ok "$label: B answers on its own socket" || bad "$label: B's own socket does not answer"
  [ "$(pgrep -u ia -fc __serve)" = 1 ] && [ "$(pgrep -u ib -fc __serve)" = 1 ] && ok "$label: one engine per user" || bad "$label: not exactly one engine per user"
  [ "$(stat -c %a "$sa")" = 600 ] && [ "$(stat -c %a "$(dirname "$sa")")" = 700 ] && ok "$label: socket 0600 in a 0700 folder" || bad "$label: socket modes are $(stat -c %a "$sa") in $(stat -c %a "$(dirname "$sa")")"
  [ "$(stat -c %a /home/ia/.local/share/podman-portable/instances/default)" = 700 ] && ok "$label: data folder 0700" || bad "$label: data folder is not 0700"
  # B against A, and the reverse.
  r=$(probe ib "$sa"); [ "$r" = EACCES ] && ok "$label: B connecting to A's socket: EACCES" || bad "$label: B connecting to A's socket gave [$r], want EACCES"
  r=$(probe ia "$sb"); [ "$r" = EACCES ] && ok "$label: A connecting to B's socket: EACCES" || bad "$label: A connecting to B's socket gave [$r], want EACCES"
  for d in /home/ia/.local/share/podman-portable/instances/default "$(dirname "$sa")"; do
    o=$(as ib "$xb" -- ls "$d" 2>&1); [ $? -ne 0 ] && echo "$o" | grep -q 'Permission denied' && ok "$label: B listing $d: Permission denied" || bad "$label: B listing $d gave [$o]"
  done
  o=$(as ib "$xb" -- cat /home/ia/.local/share/podman-portable/instances/default/engine.json 2>&1); echo "$o" | grep -q 'Permission denied' && ok "$label: B reading A's engine.json: Permission denied" || bad "$label: B read A's engine.json: [$o]"
  # No host TCP port answers the Podman API.
  for p in $(ss -ltnH 2>/dev/null | awk '{print $4}' | sed 's/.*://' | sort -u); do
    [ "$(curl -s -m 3 "http://127.0.0.1:$p/_ping" 2>/dev/null || true)" != OK ] || bad "$label: host port $p answers the Podman API"
  done
  ok "$label: no listening host TCP port answers /_ping"
  # B stops; A stays.
  as ib "$xb" -- "$EXE" stop || bad "$label: B stop"
  [ "$(probe ia "$sa")" = OK ] && ok "$label: A still answers after B stopped" || bad "$label: A's engine gone after B stopped"
  as ia "$xa" -- "$EXE" stop || bad "$label: A stop"
  [ ! -e "$sa" ] && [ ! -e "$sb" ] || bad "$label: socket left after stop"
}
ua=/run/user/$(id -u ia); ub=/run/user/$(id -u ib)
round "with XDG_RUNTIME_DIR" "$ua" "$ub"
round "without XDG_RUNTIME_DIR (sockets under each home)" "" ""
[ "$failed" = 0 ] && echo "isolation: OK"
exit "$failed"
