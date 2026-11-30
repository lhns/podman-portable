#!/usr/bin/env bash
# App check on Linux: Java, postgres (restart, engine restart, SELECT 1 over the published port) and nginx through the launcher's podman. Prints a timing line
# per step ("APP TIME <step> <s> s") and "APP FAIL <what>" per failure; exits 1 on any failure. Windows twin: ci/app-check.ps1.
# Env: PODMAN (the client to use), ENGINE_CTL (script that takes "restart"), JAVA_DIR (folder of tests/apps, default: ../tests/apps beside this script)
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
pg_probe() { # a real SELECT 1 in the PostgreSQL wire protocol over the published port, answered within 10 s
  python3 - <<'PY'
import socket, sys, time
end = time.time() + 10
def rd(s, n):
    b = b""
    while len(b) < n:
        c = s.recv(n - len(b))
        if not c:
            raise OSError("connection closed")
        b += c
    return b
def msg(s):  # one backend message: type byte, int32 length (counting itself), body
    h = rd(s, 5)
    n = int.from_bytes(h[1:5], "big")
    return h[0:1], (rd(s, n - 4) if n > 4 else b"")
def select1(s):  # None when fine, else why not
    p = b"user\x00postgres\x00database\x00postgres\x00\x00"
    s.sendall((8 + len(p)).to_bytes(4, "big") + bytes([0, 3, 0, 0]) + p)  # startup, protocol 3.0, trust auth
    while True:
        t, b = msg(s)
        if t == b"E": return "startup error: %r" % b
        if t == b"R" and b[:4] != bytes(4): return "server asks for authentication, trust expected"
        if t == b"Z": break
    s.sendall(b"Q" + (13).to_bytes(4, "big") + b"SELECT 1\x00")
    got = None
    while True:
        t, b = msg(s)
        if t == b"E": return "query error: %r" % b
        if t == b"D": got = b[6:]  # DataRow: int16 columns, int32 length, text
        if t == b"Z": break
    s.sendall(b"X" + (4).to_bytes(4, "big"))
    return None if got == b"1" else "DataRow carries %r, want 1" % got
while time.time() < end:
    try:
        s = socket.create_connection(("127.0.0.1", 15432), timeout=max(0.5, end - time.time()))
        s.settimeout(max(0.5, end - time.time()))
        why = select1(s)
        s.close()
        if why is None:
            print("APP port answers SELECT 1: DataRow 1, ReadyForQuery"); sys.exit(0)
        print("APP port:", why)
    except OSError as e:
        print("APP port:", e)
    time.sleep(1)
sys.exit(1)
PY
}
begin pg-start
"$PODMAN" volume create pgvol >/dev/null
"$PODMAN" run -d --name pg -e POSTGRES_HOST_AUTH_METHOD=trust -e PGDATA=/v/pg -v pgvol:/v -p 127.0.0.1:15432:5432 "$PG" >/dev/null || pgf "postgres: run"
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
pg_probe || pgf "postgres: SELECT 1 on port 15432 gets no answer from the host"
end port-before-restart
begin pg-restart
"$PODMAN" restart pg >/dev/null || pgf "postgres: restart"
if ready pg 300; then end pg-restart-ready; else pgf "postgres: not ready after restart in 300 s"; diag pg; fi
n=$("$PODMAN" exec pg psql -U postgres -h 127.0.0.1 -tAc 'select count(*) from pgbench_accounts' 2>&1)
echo "APP rows after restart: $n"; [ "$n" = 500000 ] || pgf "postgres: pgbench_accounts has [$n] rows after restart, want 500000"
begin port-after-restart
pg_probe || pgf "postgres: SELECT 1 on port 15432 gets no answer from the host after restart"
end port-after-restart
# Engine restart: the volume outlives the engine, the published port comes back with the container. Only when postgres runs at all.
if [ "$pgbad" = 0 ]; then
  "$PODMAN" exec pg psql -U postgres -h 127.0.0.1 -qc "create table ck(v text); insert into ck values ('engine-restart')" >/dev/null || pgf "postgres: writing the check row"
  begin engine-restart
  if [ -z "${ENGINE_CTL:-}" ]; then pgf "engine restart: no ENGINE_CTL given"; else
    "$ENGINE_CTL" restart || pgf "engine restart failed"
    up=0; for _ in $(seq 60); do "$PODMAN" info >/dev/null 2>&1 && { up=1; break; }; sleep 2; done
    [ $up = 1 ] || pgf "engine restart: the engine does not answer in 120 s"
    end engine-restart
    "$PODMAN" start pg >/dev/null || pgf "postgres: start after the engine restart"
    if ready pg 300; then end pg-engine-restart-ready; else pgf "postgres: not ready after the engine restart in 300 s"; diag pg; fi
    v=$("$PODMAN" exec pg psql -U postgres -h 127.0.0.1 -tAc 'select v from ck' 2>&1)
    echo "APP row after engine restart: $v"; [ "$v" = engine-restart ] || pgf "postgres: row after the engine restart is [$v], want engine-restart"
    n=$("$PODMAN" exec pg psql -U postgres -h 127.0.0.1 -tAc 'select count(*) from pgbench_accounts' 2>&1)
    [ "$n" = 500000 ] || pgf "postgres: pgbench_accounts has [$n] rows after the engine restart, want 500000"
    begin port-after-engine-restart
    pg_probe || pgf "postgres: SELECT 1 on port 15432 gets no answer from the host after the engine restart"
    end port-after-engine-restart
  fi
fi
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
