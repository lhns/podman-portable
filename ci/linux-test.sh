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
step "the engine API is on no host TCP port"
# The sandbox keeps one dead-end loopback port (see runscFlags); no host port may answer the Podman API.
for p in $(ss -ltnH 2>/dev/null | awk '{print $4}' | sed 's/.*://' | sort -u); do
  r=$(curl -s -m 3 "http://127.0.0.1:$p/_ping" 2>/dev/null || true)
  [ "$r" != OK ] || bad "host port $p answers the Podman API"
done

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

step "install: the launcher as podman and docker; the first client call starts the engine"
bin=$HOME/.local/bin
"$EXE" install || bad "install"
for n in podman-portable podman docker; do [ -e "$bin/$n" ] || bad "install: $bin/$n missing"; done
export PATH=$bin:$PATH
[ "$(command -v podman)" = "$bin/podman" ] || bad "podman on PATH is not the installed one"
[ "$(engines)" = 0 ] || bad "engine running before the first client call"
errf=$(mktemp)
out=$(podman version --format '{{.Server.Version}}' 2>"$errf")
echo "linux-test: wrapped podman: stdout [$out], stderr [$(cat "$errf")]"
[ "$out" = "$PODMAN_VERSION" ] || bad "wrapped podman: stdout is [$out], want exactly $PODMAN_VERSION"
[ "$(grep -c . "$errf")" = 1 ] && grep -q 'starting the engine' "$errf" || bad "the auto-start must print exactly one line on stderr"
podman run --rm "$img" sh -c 'exit 42'; [ $? = 42 ] || bad "wrapped podman: exit code not passed through"
out=$(echo hi | podman run -i --rm "$img" cat); [ "$out" = hi ] || bad "wrapped podman: stdin not passed through (got [$out])"
podman run -d --name jsoncheck "$img" sleep 120 >/dev/null
podman ps -a --format json | python3 -c 'import json,sys; d=json.load(sys.stdin); assert any("jsoncheck" in c["Names"] for c in d), d' || bad "podman ps --format json does not parse"
podman rm -f jsoncheck >/dev/null
docker compose version || bad "wrapped docker compose version"
out=$(docker run --rm "$img" echo ok); [ "$out" = ok ] || bad "wrapped docker run"
"$EXE" podman --version || bad "podman-portable podman --version"
[ ! -e "$HOME/.docker" ] && [ ! -e "$HOME/.config/containers/podman-connections.json" ] || echo "linux-test: note: client config exists in HOME (the stock-client test above made it)"
"$EXE" stop || bad "stop after install test"

step "acceptance: 10 steps through the wrapped podman and docker, against a launcher-started engine"
export SHARE_DIR=$HOME/share EXE
mkdir -p "$SHARE_DIR"
"$EXE" start --share "$SHARE_DIR" || bad "start with --share"
sock=$("$EXE" status | sed -n 's/.*DOCKER_HOST=unix:\/\/\([^ ]*\).*/\1/p' | head -1)
unset DOCKER_CONFIG
CONTAINER_HOST=unix://$sock PODMAN_BIN="$bin/podman" ENGINE_CTL="$CTL" RESULTS_DIR="$OUT" bash "$ACC/run.sh"
"$EXE" logs -n 40 > "$OUT/engine-logs.txt" 2>&1
"$EXE" stop || bad "final stop"
step "uninstall after stop removes the unpacked files, keeps the data"
"$EXE" uninstall || bad "uninstall"
[ -d "$HOME/.local/share/podman-portable/instances/default/storage" ] || bad "data gone without --purge-data"
for n in podman-portable podman docker; do [ ! -e "$bin/$n" ] && [ ! -L "$bin/$n" ] || bad "uninstall left $bin/$n"; done
[ "$failed" = 0 ] && echo "linux-test: OK"
exit "$failed"
