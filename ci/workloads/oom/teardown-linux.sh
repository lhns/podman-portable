#!/usr/bin/env bash
# Teardown cost of a container (node engine-linux-idle-sentry-cpu): CPU-seconds this uid's processes spend per `podman run --rm
# alpine true` and per `podman exec <c> true`, from the burst's start until the host is quiet again, and how long that tail lasts.
# The same method for podman-portable's Linux engine (EXE set: started here, all its processes run as this user) and for stock
# rootless Podman (EXE unset: `podman` on PATH, its podman, conmon, crun, pasta and container processes run as this user).
# CPU is the usage_usec of the cgroup $CG (cpu.stat; the workflow runs this script in a unit in the user's slice, so it covers the
# script, the clients, the engine and stock's conmon and containers, ended processes included: a /proc scan misses short-lived
# processes, which is all of stock's). Quiet is a 3 s sample at most 0.06 cores. The idle rate measured before a burst is
# subtracted over the burst and its tail. A /proc scan of this uid's processes still names the long-lived ones that used most.
# Prints "TD <label> <row> <value>" lines and, per burst, a "TD <label> top-<burst> ..." line with the processes that used most.
# Env: PODMAN (the client), LABEL, OUT (folder), CG (cgroup folder), EXE (podman-portable's launcher, or unset for stock), N_RUN (30), N_EXEC (100),
# PROFILE=1: the cost of single programs (host: podman, conmon, crun; engine: the same via runsc exec), and for the engine a
# 30 s Sentry CPU profile across a burst of runs, a 20 s one across execs, and the programs execve'd per run and exec (strace).
set -u
: "${PODMAN:?}" "${LABEL:?}" "${OUT:?}" "${CG:?}"
N_RUN=${N_RUN:-30} N_EXEC=${N_EXEC:-100}
ALP=mirror.gcr.io/library/alpine:3.20
mkdir -p "$OUT"
tck=$(getconf CLK_TCK)
td() { echo "TD $LABEL $*" | tee -a "$OUT/teardown-$LABEL.txt"; }
ticks() { # [snapshot file]: utime+stime (clock ticks) of this uid's processes; with a file, "pid comm ticks" per process there
  local s=0 p l c f=${1:-}
  [ -n "$f" ] && : > "$f"
  for p in /proc/[0-9]*; do
    [ -O "$p" ] || continue
    l=$(cat "$p/stat" 2>/dev/null) || continue
    c=${l#*(}; c=${c%%)*}; c=${c// /_}
    l=${l##*) }; set -- $l
    [ $# -ge 13 ] || continue
    s=$(( s + ${12} + ${13} ))
    [ -n "$f" ] && echo "${p#/proc/} $c $(( ${12} + ${13} ))" >> "$f"
  done
  echo "$s"
}
# Processes that ended in between are not in either snapshot: their time is in the totals only (top lists the survivors, plus
# "ended" for the rest).
top_delta() { # snapshot a, snapshot b, total ticks: the 8 processes that used most in between, "comm:pid=seconds"
  awk -v t="$tck" -v tot="$3" 'NR == FNR { a[$1] = $3; next } { d = $3 - ($1 in a ? a[$1] : 0); if (d > 0) { s += d; printf "%d %s:%s=%.2f\n", d, $2, $1, d / t } }
    END { printf "0 ended=%.2f\n", (tot - s) / t }' "$1" "$2" | sort -rn | head -9 | cut -d' ' -f2- | tr '\n' ' '
}
now_ns() { date +%s%N; }
usage() { awk '$1 == "usage_usec" { print $2 }' "$CG/cpu.stat"; }  # microseconds
rate() { awk -v d="$1" -v ns="$2" 'BEGIN { printf "%.4f", d / 1e6 / (ns / 1e9) }'; }
# quiet [max s]: waits until a 3 s sample is at most 0.06 cores; sets idle (that sample's rate) and waited (s).
quiet() {
  local max=${1:-240} a b t0 t1
  waited=0
  while :; do
    t0=$(now_ns); a=$(usage); sleep 3; b=$(usage); t1=$(now_ns)
    idle=$(rate $(( b - a )) $(( t1 - t0 ))); waited=$((waited + 3))
    if awk -v r="$idle" 'BEGIN { exit !(r <= 0.06) }' || [ "$waited" -ge "$max" ]; then return; fi
  done
}
# burst <name> <count> <command...>: runs the command count times, then waits for quiet; prints the CPU per operation above the
# idle rate measured before, the burst's wall time, the tail after it until quiet, and the top processes. With DELAYED=<s>, it
# also waits until <s> after the burst's end and then for quiet again, and prints that total as <name>-full-cpu-per-op (exec
# sessions' conmon runs its exit command only after exit_command_delay, 300 s by default).
burst() {
  local name=$1 n=$2; shift 2
  local base t0 t1 t2 a b ua ub fails=0 i snap=$(mktemp -d) err=""
  quiet; base=$idle
  t0=$(now_ns); ua=$(usage); a=$(ticks "$snap/a")
  for i in $(seq "$n"); do
    if ! o=$("$@" 2>&1); then fails=$((fails + 1)); [ -n "$err" ] || err=$(echo "$o" | tail -3 | tr '\n' ' ' | cut -c1-300); fi
  done
  t1=$(now_ns)
  quiet; t2=$(now_ns)
  # The quiet sample's 3 s are part of the tail, the end is its end.
  ub=$(usage); b=$(ticks "$snap/b")
  local per tail wall
  per=$(awk -v d=$(( ub - ua )) -v ns=$(( t2 - t0 )) -v base="$base" -v n="$n" 'BEGIN { printf "%.3f", (d / 1e6 - base * ns / 1e9) / n }')
  wall=$(awk -v ns=$(( t1 - t0 )) 'BEGIN { printf "%.1f", ns / 1e9 }')
  tail=$(awk -v ns=$(( t2 - t1 )) 'BEGIN { printf "%.0f", ns / 1e9 - 3 }')
  td "$name-cpu-per-op $per"
  td "$name-burst-wall-s $wall"
  td "$name-tail-s $tail"
  td "$name-failures $fails"
  [ -n "$err" ] && td "first-failure-$name $err"
  td "top-$name idle-before $base; $(top_delta "$snap/a" "$snap/b" $(( b - a )))"
  if [ -n "${DELAYED:-}" ]; then
    local r=$(( DELAYED - (t2 - t1) / 1000000000 ))
    [ "$r" -gt 0 ] && sleep "$r"
    quiet; local t3 u3; t3=$(now_ns); u3=$(usage)
    per=$(awk -v d=$(( u3 - ua )) -v ns=$(( t3 - t0 )) -v base="$base" -v n="$n" 'BEGIN { printf "%.3f", (d / 1e6 - base * ns / 1e9) / n }')
    td "$name-full-cpu-per-op $per"
    td "$name-full-span-s $(awk -v ns=$(( t3 - t0 )) 'BEGIN { printf "%.0f", ns / 1e9 }')"
  fi
  rm -rf "$snap"
}

if [ -n "${EXE:-}" ]; then
  timeout 300 "$EXE" start >/dev/null 2>&1 || { td "engine-start FAIL"; exit 0; }
  sock=$("$EXE" status | sed -n 's/.*DOCKER_HOST=unix:\/\/\([^ ]*\).*/\1/p' | head -1)
  export CONTAINER_HOST=unix://$sock
fi
td "cgroup $CG $(grep -c . /proc/self/cgroup) $(cat /proc/self/cgroup)"
for _ in 1 2 3; do o=$(timeout 300 "$PODMAN" pull -q "$ALP" 2>&1) && break; td "pull-failed $(echo "$o" | tail -2 | tr '\n' ' ')"; sleep 10; done
# Warm-up: the first runs pay for image layers, the network and caches.
for _ in 1 2 3; do timeout 120 "$PODMAN" run --rm "$ALP" true >/dev/null 2>&1; done

burst run-1 1 timeout 120 "$PODMAN" run --rm "$ALP" true
burst run "$N_RUN" timeout 120 "$PODMAN" run --rm "$ALP" true
"$PODMAN" rm -f td-x >/dev/null 2>&1
"$PODMAN" run -d --name td-x "$ALP" sleep 100000 >/dev/null 2>&1
burst exec-1 1 timeout 120 "$PODMAN" exec td-x true
DELAYED=${EXEC_DELAYED:-} burst exec "$N_EXEC" timeout 120 "$PODMAN" exec td-x true
"$PODMAN" rm -f -t 0 td-x >/dev/null 2>&1
if [ -n "${EXE:-}" ]; then
  # Processes in the engine: conmon left as zombies (the podman service is the guest's pid 1) and exec conmons still waiting.
  z=$("$PODMAN" run --rm --pid host "$ALP" sh -c 'n=0; c=0; for f in /proc/[0-9]*/stat; do s=$(cut -d" " -f3 "$f" 2>/dev/null); [ "$s" = Z ] && n=$((n + 1)); c=$((c + 1)); done; echo "$n $c"' 2>&1)
  td "engine-zombies $(echo "$z" | cut -d' ' -f1)"
  td "engine-processes $(echo "$z" | cut -d' ' -f2)"
fi

# cost <name> <count> <command...>: CPU-s per call of a command, from quiet to quiet (the idle rate subtracted).
cost() {
  local name=$1 n=$2; shift 2
  local base t0 t1 u0 u1 i
  quiet; base=$idle; t0=$(now_ns); u0=$(usage)
  for i in $(seq "$n"); do "$@" >/dev/null 2>&1; done
  quiet; t1=$(now_ns); u1=$(usage)
  td "cost-$name $(awk -v d=$(( u1 - u0 )) -v ns=$(( t1 - t0 )) -v base="$base" -v n="$n" 'BEGIN { printf "%.3f", (d / 1e6 - base * ns / 1e9) / n }')"
}
if [ "${PROFILE:-}" = 1 ] && [ -z "${EXE:-}" ]; then
  # Single processes on the host, for the engine's costs below.
  for c in "podman --version" "conmon --version" "crun --version" "true"; do cost "host-${c%% *}" 10 $c; done
fi
if [ -n "${EXE:-}" ] && [ "${PROFILE:-}" = 1 ]; then
  st="${XDG_DATA_HOME:-$HOME/.local/share}/podman-portable/instances/default/engine.json"
  runsc=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["runsc"])' "$st" 2>/dev/null)
  id=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$st" 2>/dev/null)
  mapfile -t fl_ < <(python3 -c 'import json,sys; print("\n".join(json.load(open(sys.argv[1])).get("flags") or []))' "$st" 2>/dev/null)
  rs() { "$runsc" "${fl_[@]}" "$@"; }
  # Single processes in the engine (runsc exec; its own cost is the "true" row): a Go program (podman), conmon, crun.
  for c in "true" "podman --version" "conmon --version" "crun --version" "podman ps -a -q"; do cost "engine-${c// /_}" 10 rs exec "$id" $c; done
  # Where the Sentry's CPU goes across a burst of runs: a 30 s CPU profile while 30 podman run --rm run (and their tails).
  quiet
  rs debug --profile-cpu="$OUT/burst-$LABEL.cpu.pprof" --duration=30s "$id" >/dev/null 2>"$OUT/burst-$LABEL.err" &
  pp=$!; sleep 1
  t0=$(now_ns); n=0
  while [ $(( ($(now_ns) - t0) / 1000000000 )) -lt 26 ]; do timeout 120 "$PODMAN" run --rm "$ALP" true >/dev/null 2>&1; n=$((n + 1)); done
  wait $pp
  td "profile-runs $n runs in the 30 s profile, $(stat -c %s "$OUT/burst-$LABEL.cpu.pprof" 2>/dev/null || echo none) bytes"
  quiet
  rs debug --profile-cpu="$OUT/execs-$LABEL.cpu.pprof" --duration=20s "$id" >/dev/null 2>>"$OUT/burst-$LABEL.err" &
  pp=$!; sleep 1
  "$PODMAN" rm -f td-y >/dev/null 2>&1; "$PODMAN" run -d --name td-y "$ALP" sleep 100000 >/dev/null 2>&1
  t0=$(now_ns); n=0
  while [ $(( ($(now_ns) - t0) / 1000000000 )) -lt 17 ]; do timeout 120 "$PODMAN" exec td-y true >/dev/null 2>&1; n=$((n + 1)); done
  wait $pp
  td "profile-execs $n execs in the 20 s profile, $(stat -c %s "$OUT/execs-$LABEL.cpu.pprof" 2>/dev/null || echo none) bytes"
  # Which programs the engine starts per operation: execve traced in the Sentry (its log is the engine's stderr) for 5 runs and
  # 5 execs, between marker containers.
  quiet
  rs debug --strace=execve,execveat "$id" >/dev/null 2>&1
  "$PODMAN" run --rm "$ALP" echo TD-MARK-RUNS >/dev/null 2>&1
  for i in 1 2 3 4 5; do timeout 120 "$PODMAN" run --rm "$ALP" true >/dev/null 2>&1; done
  sleep 5
  "$PODMAN" run --rm "$ALP" echo TD-MARK-EXECS >/dev/null 2>&1
  for i in 1 2 3 4 5; do timeout 120 "$PODMAN" exec td-y true >/dev/null 2>&1; done
  sleep 5
  "$PODMAN" run --rm "$ALP" echo TD-MARK-END >/dev/null 2>&1
  rs debug --strace=off "$id" >/dev/null 2>&1
  "$PODMAN" rm -f -t 0 td-y >/dev/null 2>&1
  cp "${XDG_DATA_HOME:-$HOME/.local/share}"/podman-portable/instances/default/logs/engine-*.err "$OUT/" 2>/dev/null
  td "strace-lines $(cat "$OUT"/engine-*.err 2>/dev/null | grep -c 'execve')"
fi
[ -n "${EXE:-}" ] && "$EXE" stop >/dev/null 2>&1
exit 0
