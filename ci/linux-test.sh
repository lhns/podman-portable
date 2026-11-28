#!/usr/bin/env bash
# Runs as the fresh unprivileged CI user (see the linux job in ci.yml): the launcher starts the engine, the stock podman
# remote client and the Docker CLI use it, stop ends it, then the 10-step acceptance of the pinned gvisor-windows checkout
# runs against an engine the launcher started.
# Env: CTL (ci/linux-engine-ctl.sh) EXE PODMAN DOCKER ACC (the checkout's test/e2e/podman-acceptance) OUT (results folder), PODMAN_VERSION
set -u
: "${CTL:?}" "${EXE:?}" "${PODMAN:?}" "${DOCKER:?}" "${ACC:?}" "${OUT:?}" "${PODMAN_VERSION:?}"
img=mirror.gcr.io/library/alpine:3.20
failed=0
bad() { echo "linux-test: FAIL: $*"; failed=1; }
step() { echo "linux-test: --- $*"; }
mem() { # what the engine's processes hold
  echo "linux-test: MEMORY $1"
  ps -u "$(id -u)" -o rss=,comm= --sort=-rss | head -6 | awk '{printf "linux-test: MEMORY   %-24s %6.0f MB\n", $2, $1/1024}'
  ps -u "$(id -u)" -o rss= | awk '{s+=$1} END {printf "linux-test: MEMORY total %.0f MB over %d processes of this user\n", s/1024, NR}'
}
engines() { pgrep -u "$(id -u)" -f '__serve|runsc' | wc -l; }
mkdir -p "$OUT"
echo "linux-test: user $(id -un) uid $(id -u) groups: $(id -Gn); launcher $(stat -c %s "$EXE") bytes"

step "status before start"
"$EXE" status; [ $? = 1 ] || bad "status exit, want 1 (not running)"

step "start (first run unpacks)"
t0=$(date +%s); "$EXE" start || bad "start"; echo "linux-test: start took $(( $(date +%s) - t0 )) s including the unpack"
du -sh "$HOME/.local/share/podman-portable"/* 2>/dev/null
"$EXE" status || bad "status after start"
step "second start attaches"
o=$("$EXE" start 2>&1); echo "$o"; echo "$o" | grep -q 'already runs' || bad "second start did not attach"
[ "$(pgrep -u "$(id -u)" -fc '__serve')" = 1 ] || bad "not exactly one supervisor"
mem "engine just started"

step "stock podman remote client through the printed connection line"
st=$("$EXE" status); echo "$st"
line=$(echo "$st" | sed -n 's/^ *podman: *podman //p' | head -1)
echo "linux-test: connection line: podman $line"
"$PODMAN" $line || bad "podman system connection add"
"$PODMAN" version || bad "podman version"
[ "$("$PODMAN" version --format '{{.Server.Version}}')" = "$PODMAN_VERSION" ] || bad "server version is not $PODMAN_VERSION"
out=$("$PODMAN" run --rm "$img" echo ok); echo "podman run output: $out"
[ "$out" = ok ] || bad "podman run --rm alpine echo ok"
mem "after the first container"

step "docker CLI over the socket"
export DOCKER_HOST=$(echo "$st" | sed -n 's/.*DOCKER_HOST=\(unix:[^ ]*\).*/\1/p' | head -1)
echo "linux-test: DOCKER_HOST=$DOCKER_HOST"
"$DOCKER" version || bad "docker version"
out=$("$DOCKER" run --rm "$img" echo ok); echo "docker run output: $out"
[ "$out" = ok ] || bad "docker run --rm alpine echo ok"
unset DOCKER_HOST

step "uninstall refuses while the engine runs"
"$EXE" uninstall && bad "uninstall succeeded while the engine runs"

step "stop"
sock=$(echo "$st" | sed -n 's/.*DOCKER_HOST=unix:\/\/\([^ ]*\).*/\1/p' | head -1)
"$EXE" stop || bad "stop"
[ "$(engines)" = 0 ] || { bad "processes left after stop"; ps -u "$(id -u)" -o pid,args; }
[ ! -e "$sock" ] || bad "socket left after stop"
"$EXE" status && bad "status says running after stop"

step "acceptance: 10 steps against a launcher-started engine"
export SHARE_DIR=$HOME/share EXE
mkdir -p "$SHARE_DIR"
"$EXE" start --share "$SHARE_DIR" || bad "start with --share"
sock=$("$EXE" status | sed -n 's/.*DOCKER_HOST=unix:\/\/\([^ ]*\).*/\1/p' | head -1)
CONTAINER_HOST=unix://$sock PODMAN_BIN="$PODMAN" ENGINE_CTL="$CTL" RESULTS_DIR="$OUT" bash "$ACC/run.sh"
"$EXE" logs -n 40 > "$OUT/engine-logs.txt" 2>&1
"$EXE" stop || bad "final stop"
step "uninstall after stop removes the unpacked files, keeps the data"
"$EXE" uninstall || bad "uninstall"
[ -d "$HOME/.local/share/podman-portable/instances/default/storage" ] || bad "data gone without --purge-data"
[ "$failed" = 0 ] && echo "linux-test: OK"
exit "$failed"
