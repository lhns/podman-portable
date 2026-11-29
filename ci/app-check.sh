#!/usr/bin/env bash
# App check on Linux: Java, postgres (restart, port from the host) and nginx through the launcher's podman. Prints a timing line
# per step ("APP TIME <step> <s> s") and "APP FAIL <what>" per failure; exits 1 on any failure. Windows twin: ci/app-check.ps1.
# Env: PODMAN (the client to use), JAVA_DIR (folder of tests/apps, default: ../tests/apps beside this script)
set -u
PODMAN=${PODMAN:-podman}
JAVA_DIR=${JAVA_DIR:-$(dirname "$0")/../tests/apps}
PG=docker.io/library/postgres:16
failed=0
pgbad=0; pgfirst=; pgdiagf=$(mktemp)
pgf() { echo "APP pg-problem $*"; pgbad=1; [ -n "$pgfirst" ] || pgfirst=$*; }
fail() { echo "APP FAIL $*"; failed=1; }
t0=0
begin() { t0=$(date +%s); echo "APP BEGIN $1"; }
end() { echo "APP TIME $1 $(( $(date +%s) - t0 )) s"; }
diag() { echo "APP diag $1: $("$PODMAN" inspect -f 'status={{.State.Status}} exit={{.State.ExitCode}} error={{.State.Error}} oom={{.State.OOMKilled}}' "$1" 2>&1)"; "$PODMAN" logs "$1" 2>&1 | tail -40; }
pgdiag() { # why postgres did not start: log config, then the same command in the foreground, with the volume and without
  echo "APP diag logconfig: $("$PODMAN" inspect pg -f '{{.HostConfig.LogConfig.Type}} {{.HostConfig.LogConfig.Path}} {{.State.Error}}' 2>&1)"
  echo "APP diag foreground with the volume:"
  "$PODMAN" run --rm --name pgdiag -e POSTGRES_PASSWORD=pw -e PGDATA=/v/pg -v pgvol:/v "$PG" 2>&1 | head -60 | tee -a "$pgdiagf" &
  sleep 45; "$PODMAN" rm -f pgdiag >/dev/null 2>&1; wait
  echo "APP diag foreground without the volume (default PGDATA):"
  "$PODMAN" run --rm --name pgdiag -e POSTGRES_PASSWORD=pw "$PG" 2>&1 | head -60 | tee -a "$pgdiagf" &
  sleep 45; "$PODMAN" rm -f pgdiag >/dev/null 2>&1; wait
}
cleanup() { "$PODMAN" rm -f pg web pgdiag >/dev/null 2>&1; "$PODMAN" volume rm -f pgvol >/dev/null 2>&1; }
trap cleanup EXIT
cleanup

# --- Java
begin java
b64=$(tr -d '\r' < "$JAVA_DIR/java-check.sh" | base64 -w0)
o=$("$PODMAN" run --rm -e JVM_DIAG=0 docker.io/library/eclipse-temurin:21-jdk sh -c "echo $b64 | base64 -d >/tmp/c.sh && sh /tmp/c.sh" 2>&1)
echo "$o"
while IFS= read -r want; do [ -z "$want" ] || echo "$o" | grep -qF -- "$want" || fail "java: missing line: $want"; done < <(tr -d '\r' < "$JAVA_DIR/java-check.expected")
echo "$o" | grep -q hs_err_ && fail "java: JVM crash report (hs_err_)"
end java

# --- Postgres
ready() { # container, seconds: pg_isready over TCP (the init server of the image listens on its socket only)
  local d=$(( $(date +%s) + $2 ))
  while [ "$(date +%s)" -lt "$d" ]; do
    "$PODMAN" exec "$1" pg_isready -U postgres -h 127.0.0.1 -q 2>/dev/null && return 0
    [ "$("$PODMAN" inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ] || return 1  # exited: no point waiting
    sleep 2
  done
  return 1
}
ssl_probe() { # the SSLRequest of the PostgreSQL protocol to the published port: one byte, N or S, within 10 s
  python3 - <<'PY'
import socket, sys, time
end = time.time() + 10
while time.time() < end:
    try:
        s = socket.create_connection(("127.0.0.1", 15432), timeout=max(0.5, end - time.time()))
        s.settimeout(max(0.5, end - time.time()))
        s.sendall(bytes([0, 0, 0, 8, 4, 0xD2, 0x16, 0x2F]))
        b = s.recv(1)
        if b in (b"N", b"S"):
            print("APP port answers", b.decode()); sys.exit(0)
        print("APP port answered", b)
    except OSError as e:
        print("APP port:", e)
    time.sleep(1)
sys.exit(1)
PY
}
begin pg-start
"$PODMAN" volume create pgvol >/dev/null
"$PODMAN" run -d --name pg -e POSTGRES_PASSWORD=pw -e PGDATA=/v/pg -v pgvol:/v -p 127.0.0.1:15432:5432 "$PG" >/dev/null || pgf "postgres: run"
if ready pg 300; then end pg-ready; else pgf "postgres: not ready in 300 s"; diag pg; pgdiag; fi
begin pgbench-init
"$PODMAN" exec pg pgbench -U postgres -i -s 5 postgres 2>&1 | tail -5; [ "${PIPESTATUS[0]}" = 0 ] || pgf "postgres: pgbench -i"
end pgbench-init
begin pgbench-rw
o=$("$PODMAN" exec pg pgbench -U postgres -c 4 -T 20 postgres 2>&1); rc=$?; echo "$o" | grep -E 'tps|transactions'; [ $rc = 0 ] || { echo "$o" | tail -5; pgf "postgres: pgbench read-write exit $rc"; }
end pgbench-rw
begin pgbench-ro
o=$("$PODMAN" exec pg pgbench -U postgres -S -c 4 -T 20 postgres 2>&1); rc=$?; echo "$o" | grep -E 'tps|transactions'; [ $rc = 0 ] || { echo "$o" | tail -5; pgf "postgres: pgbench select-only exit $rc"; }
end pgbench-ro
begin port-before-restart
ssl_probe || pgf "postgres: port 15432 does not answer from the host"
end port-before-restart
begin pg-restart
"$PODMAN" restart pg >/dev/null || pgf "postgres: restart"
if ready pg 300; then end pg-restart-ready; else pgf "postgres: not ready after restart in 300 s"; diag pg; fi
n=$("$PODMAN" exec pg psql -U postgres -h 127.0.0.1 -tAc 'select count(*) from pgbench_accounts' 2>&1)
echo "APP rows after restart: $n"; [ "$n" = 500000 ] || pgf "postgres: pgbench_accounts has [$n] rows after restart, want 500000"
begin port-after-restart
ssl_probe || pgf "postgres: port 15432 does not answer from the host after restart"
end port-after-restart
"$PODMAN" rm -f pg >/dev/null; "$PODMAN" volume rm -f pgvol >/dev/null
# Postgres does not gate on Linux yet (tech tree: "Postgres fails on the Linux engine"); a pass must be noticed.
if [ "$pgbad" = 1 ]; then echo "APP KNOWN postgres-linux: $(grep -m1 -E 'error|not permitted' "$pgdiagf" 2>/dev/null || echo "$pgfirst")"
else echo "APP UNEXPECTED-PASS postgres-linux"; fi

# --- nginx
http_ok() { # seconds
  local d=$(( $(date +%s) + $1 ))
  while [ "$(date +%s)" -lt "$d" ]; do
    [ "$(curl -s -o /dev/null -m 5 -w '%{http_code}' http://127.0.0.1:18080/)" = 200 ] && return 0
    sleep 2
  done
  return 1
}
begin nginx-start
"$PODMAN" run -d --name web -p 127.0.0.1:18080:80 docker.io/library/nginx:alpine >/dev/null || fail "nginx: run"
if http_ok 60; then end nginx-200; else fail "nginx: no 200 in 60 s"; diag web; fi
begin nginx-restart
"$PODMAN" restart web >/dev/null || fail "nginx: restart"
if http_ok 60; then end nginx-restart-200; else fail "nginx: no 200 in 60 s after restart"; diag web; fi
[ "$failed" = 0 ] && echo "APP PASS"
exit "$failed"
