#!/usr/bin/env bash
# Uncapped speed of one Linux engine exe (A/B runs on one runner, workflow linux-ab.yml): starts the engine, runs 1, 2 and 4 busy
# processes for 14 s (cpuwork.py, WORK = loop rounds) and a getppid loop for 14 s (syswork.py, CALLS), stops the engine.
# Prints "AB <label> <row> <value>" lines. Env: EXE, PODMAN, LABEL.
set -u
: "${EXE:?}" "${PODMAN:?}" "${LABEL:?}"
D=$(cd "$(dirname "$0")" && pwd)
PY=mirror.gcr.io/library/python:3.12-slim
timeout 300 "$EXE" start >/dev/null 2>&1 || { echo "AB $LABEL engine-start FAIL"; exit 0; }
sock=$("$EXE" status | sed -n 's/.*DOCKER_HOST=unix:\/\/\([^ ]*\).*/\1/p' | head -1)
export CONTAINER_HOST=unix://$sock
for _ in 1 2 3; do timeout 300 "$PODMAN" pull -q "$PY" >/dev/null 2>&1 && break; sleep 10; done
run() { local f=$1 a=$2; timeout 120 "$PODMAN" run --rm "$PY" sh -c "echo $(tr -d '\r' < "$D/$f" | base64 -w0) | base64 -d >/tmp/p.py && exec python -u /tmp/p.py $a" 2>&1; }
for p in 1 2 4; do echo "AB $LABEL cpu-free-$p $(run cpuwork.py "$p 14" | sed -n 's/^WORK //p')"; done
echo "AB $LABEL sys-free-1 $(run syswork.py 14 | sed -n 's/^CALLS //p')"
"$EXE" stop >/dev/null 2>&1
