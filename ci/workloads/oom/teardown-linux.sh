#!/usr/bin/env bash
# Teardown cost of a container (node engine-linux-idle-sentry-cpu): CPU-seconds this uid's processes spend per `podman run --rm
# alpine true` and per `podman exec <c> true`, from the burst's start until the host is quiet again, and how long that tail lasts.
# The same method for podman-portable's Linux engine (EXE set: started here, all its processes run as this user) and for stock
# rootless Podman (EXE unset: `podman` on PATH, its podman, conmon, crun, pasta and container processes run as this user).
# CPU is utime+stime of this uid's processes (/proc); quiet is a 3 s sample at most 0.06 cores. The idle rate measured before a
# burst is subtracted over the burst and its tail.
# Prints "TD <label> <row> <value>" lines and, per burst, a "TD <label> top-<burst> ..." line with the processes that used most.
# Env: PODMAN (the client), LABEL, OUT (folder), EXE (podman-portable's launcher, or unset for stock), N_RUN (30), N_EXEC (100),
# PROFILE=1 (engine only: after the measurements, one more run burst whose tail is profiled with runsc debug into $OUT).
set -u
: "${PODMAN:?}" "${LABEL:?}" "${OUT:?}"
N_RUN=${N_RUN:-30} N_EXEC=${N_EXEC:-100}
ALP=mirror.gcr.io/library/alpine:3.20
mkdir -p "$OUT"
tck=$(getconf CLK_TCK)
td() { echo "TD $LABEL $*" | tee -a "$OUT/teardown.txt"; }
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
rate() { awk -v d="$1" -v t="$tck" -v ns="$2" 'BEGIN { printf "%.4f", d / t / (ns / 1e9) }'; }
# quiet [max s]: waits until a 3 s sample is at most 0.06 cores; sets idle (that sample's rate) and waited (s).
quiet() {
  local max=${1:-240} a b t0 t1
  waited=0
  while :; do
    t0=$(now_ns); a=$(ticks); sleep 3; b=$(ticks); t1=$(now_ns)
    idle=$(rate $(( b - a )) $(( t1 - t0 ))); waited=$((waited + 3))
    if awk -v r="$idle" 'BEGIN { exit !(r <= 0.06) }' || [ "$waited" -ge "$max" ]; then return; fi
  done
}
# burst <name> <count> <command...>: runs the command count times, then waits for quiet; prints the CPU per operation above the
# idle rate measured before, the burst's wall time, the tail after it until quiet, and the top processes.
burst() {
  local name=$1 n=$2; shift 2
  local base t0 t1 t2 a b fails=0 i snap=$(mktemp -d)
  quiet; base=$idle
  t0=$(now_ns); a=$(ticks "$snap/a")
  for i in $(seq "$n"); do "$@" >/dev/null 2>&1 || fails=$((fails + 1)); done
  t1=$(now_ns)
  quiet; t2=$(now_ns)
  # The quiet sample's 3 s are part of the tail, the end is its end.
  b=$(ticks "$snap/b")
  local per tail wall
  per=$(awk -v d=$(( b - a )) -v t="$tck" -v ns=$(( t2 - t0 )) -v base="$base" -v n="$n" 'BEGIN { printf "%.3f", (d / t - base * ns / 1e9) / n }')
  wall=$(awk -v ns=$(( t1 - t0 )) 'BEGIN { printf "%.1f", ns / 1e9 }')
  tail=$(awk -v ns=$(( t2 - t1 )) 'BEGIN { printf "%.0f", ns / 1e9 - 3 }')
  td "$name-cpu-per-op $per"
  td "$name-burst-wall-s $wall"
  td "$name-tail-s $tail"
  td "$name-failures $fails"
  td "top-$name idle-before $base; $(top_delta "$snap/a" "$snap/b" $(( b - a )))"
  rm -rf "$snap"
}

if [ -n "${EXE:-}" ]; then
  timeout 300 "$EXE" start >/dev/null 2>&1 || { td "engine-start FAIL"; exit 0; }
  sock=$("$EXE" status | sed -n 's/.*DOCKER_HOST=unix:\/\/\([^ ]*\).*/\1/p' | head -1)
  export CONTAINER_HOST=unix://$sock
fi
for _ in 1 2 3; do timeout 300 "$PODMAN" pull -q "$ALP" >/dev/null 2>&1 && break; sleep 10; done
# Warm-up: the first runs pay for image layers, the network and caches.
for _ in 1 2 3; do timeout 120 "$PODMAN" run --rm "$ALP" true >/dev/null 2>&1; done

burst run-1 1 timeout 120 "$PODMAN" run --rm "$ALP" true
burst run "$N_RUN" timeout 120 "$PODMAN" run --rm "$ALP" true
"$PODMAN" rm -f td-x >/dev/null 2>&1
"$PODMAN" run -d --name td-x "$ALP" sleep 100000 >/dev/null 2>&1
burst exec-1 1 timeout 120 "$PODMAN" exec td-x true
burst exec "$N_EXEC" timeout 120 "$PODMAN" exec td-x true
"$PODMAN" rm -f -t 0 td-x >/dev/null 2>&1

if [ -n "${EXE:-}" ] && [ "${PROFILE:-}" = 1 ]; then
  # Where the engine's CPU goes in the tail: one more burst, then a 10 s CPU profile and the goroutines of the Sentry right after it.
  st="${XDG_DATA_HOME:-$HOME/.local/share}/podman-portable/instances/default/engine.json"
  runsc=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["runsc"])' "$st" 2>/dev/null)
  id=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$st" 2>/dev/null)
  mapfile -t fl_ < <(python3 -c 'import json,sys; print("\n".join(json.load(open(sys.argv[1])).get("flags") or []))' "$st" 2>/dev/null)
  quiet
  for i in $(seq 10); do timeout 120 "$PODMAN" run --rm "$ALP" true >/dev/null 2>&1; done
  timeout 30 "$runsc" "${fl_[@]}" debug --stacks "$id" >"$OUT/tail-$LABEL.stacks.txt" 2>"$OUT/tail-$LABEL.err"
  timeout 40 "$runsc" "${fl_[@]}" debug --profile-cpu="$OUT/tail-$LABEL.cpu.pprof" --duration=10s "$id" >/dev/null 2>>"$OUT/tail-$LABEL.err"
  td "profile $(stat -c %s "$OUT/tail-$LABEL.cpu.pprof" 2>/dev/null || echo none) bytes, stacks $(wc -l <"$OUT/tail-$LABEL.stacks.txt" 2>/dev/null) lines"
  # The guest's processes at that moment (the engine's podman service, conmon, cleanup processes).
  "$PODMAN" run --rm --pid host "$ALP" ps -o pid,ppid,time,args >"$OUT/tail-$LABEL.ps.txt" 2>&1 || true
fi
[ -n "${EXE:-}" ] && "$EXE" stop >/dev/null 2>&1
exit 0
