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
. /etc/os-release; echo "linux-test: KERNEL $(uname -r) $PRETTY_NAME"
echo "linux-test: user $(id -un) uid $(id -u) groups: $(id -Gn); launcher $(stat -c %s "$EXE") bytes"

[ -n "$("$EXE" --version)" ] || bad "--version prints nothing"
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
# runsc listens on no host port for the engine, and no host port may answer the Podman API.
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
# Smoke tests: run --init, a pod with two containers, save and load of an image.
out=$(podman run --init --rm "$img" echo init-ok 2>&1); echo "$out"; echo "$out" | grep -q init-ok || bad "smoke: run --init"
podman pod create --name smokepod >/dev/null
podman run -d --pod smokepod --name smoke-a "$img" sleep 120 >/dev/null
podman run -d --pod smokepod --name smoke-b "$img" sleep 120 >/dev/null
names=$(podman ps --filter pod=smokepod --filter status=running --format '{{.Names}}'); echo "linux-test: pod members: $(echo $names)"
echo "$names" | grep -q smoke-a && echo "$names" | grep -q smoke-b || bad "smoke: both pod containers running"
podman pod rm -f smokepod >/dev/null || bad "smoke: pod rm"
tar=$(mktemp --suffix=.tar)
podman tag "$img" localhost/smoke:1
podman save -o "$tar" localhost/smoke:1 || bad "smoke: podman save"
[ "$(stat -c %s "$tar")" -gt 1000000 ] || bad "smoke: saved archive too small"
podman rmi localhost/smoke:1 >/dev/null
podman load -i "$tar" || bad "smoke: podman load"
out=$(podman run --rm localhost/smoke:1 echo loaded-ok 2>&1); echo "$out" | grep -q loaded-ok || bad "smoke: run the loaded image"
podman rmi localhost/smoke:1 >/dev/null; rm -f "$tar"
# A layer with device nodes, as base images such as Amazon Linux (OpenSearch) ship: the store on a host folder cannot hold
# them in the rootless sandbox, and the unpack failed with "operation not permitted" (ADR 0021).
d=$(mktemp -d); echo dev-ok > "$d/hello"
tar -cf "$d/dev.tar" -C "$d" hello -C / dev/null dev/zero
out=$(podman import "$d/dev.tar" localhost/devnodes:1 2>&1) || bad "import of a layer with device nodes: $out"
podman rmi localhost/devnodes:1 >/dev/null 2>&1; rm -rf "$d"
# A foreign architecture needs binfmt_misc in the kernel, which the Sentry does not have: expected to fail; printed, never fatal.
out=$(timeout 300 podman run --platform linux/arm64 --rm "$img" uname -m 2>&1); rc=$?
echo "linux-test: ARM64 podman run --platform linux/arm64 alpine uname -m: exit $rc: $(echo "$out" | tr '\n' ' ' | cut -c1-400)"
# API latency: 100 wrapped `podman version` calls (each a launcher start, the relay into the sandbox, one API round trip).
lat() { # name, command...
  n=$1; shift; : > "$OUT/lat.$n"
  for i in $(seq 1 100); do s=$(date +%s%N); "$@" >/dev/null 2>&1 || bad "latency call $i failed"; echo $(( ($(date +%s%N) - s) / 1000000 )) >> "$OUT/lat.$n"; done
  sort -n "$OUT/lat.$n" | awk -v n="$n" '{a[NR]=$1; s+=$1} END {printf "linux-test: LATENCY %s: 100 calls, mean %.0f ms, median %d ms, p95 %d ms, min %d ms, max %d ms\n", n, s/NR, a[int(NR/2)+1], a[int(NR*0.95)], a[1], a[NR]}'
}
lat wrapped podman version
lat stock "$PODMAN" version
# Short names outside the image's alias file resolve to docker.io, with and without a tty flag (ADR 0005).
out=$(docker run --rm postgres:16-alpine postgres --version 2>&1); echo "$out"; echo "$out" | grep -q 'postgres (PostgreSQL) 16' || bad "short name: docker run postgres:16-alpine"
out=$(docker run -t --rm postgres:16-alpine postgres --version 2>&1); echo "$out"; echo "$out" | grep -q 'postgres (PostgreSQL) 16' || bad "short name: docker run -t postgres:16-alpine"
podman pull redis || bad "short name: podman pull redis"
out=$(podman run -t --rm redis redis-server --version 2>&1); echo "$out"; echo "$out" | grep -q 'Redis server' || bad "short name: podman run -t redis"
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
step "app check: Java, postgres (restart, engine restart, SELECT 1 on the port), nginx"
PODMAN="$bin/podman" ENGINE_CTL="$CTL" JAVA_DIR=/opt/ci/apps bash /opt/ci/app-check.sh 2>&1 | tee "$OUT/app.txt"
[ "${PIPESTATUS[0]}" = 0 ] || bad "app check"
# What the healthcheck loop had to repair (ADR 0017): reconcile catches and the events reader's errors.
grep -h "healthcheck-loop .*\(reconcile\|events:\|scheduler .* is gone\)" "$HOME/.local/share/podman-portable/instances/default/logs/"*.err 2>/dev/null | cut -c1-250 | tail -60 | sed 's/^/linux-test: /'
"$EXE" logs -n 40 > "$OUT/engine-logs.txt" 2>&1
"$EXE" stop || bad "final stop"
step "uninstall after stop removes the unpacked files, keeps the data"
"$EXE" uninstall || bad "uninstall"
[ -d "$HOME/.local/share/podman-portable/instances/default/storage" ] || bad "data gone without --purge-data"
for n in podman-portable podman docker; do [ ! -e "$bin/$n" ] && [ ! -L "$bin/$n" ] || bad "uninstall left $bin/$n"; done
[ "$failed" = 0 ] && echo "linux-test: OK"
exit "$failed"
