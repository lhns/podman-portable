#!/usr/bin/env bash
# The resource-limit checks of limits.ps1 on the Linux engine, plus report-only numbers (cpu caps, file cache). Runs as the
# fresh unprivileged CI user (see the limits-linux job in ci.yml); starts and stops the engine itself, no share.
# Result lines "LIM PASS|FAIL|INFO <name> <detail>" go to stdout and $OUT/limits.txt. INFO lines never fail the job.
# Env: EXE (the launcher), PODMAN (the stock remote client), OUT (results folder); the helper files sit next to this script.
set -u
: "${EXE:?}" "${PODMAN:?}" "${OUT:?}"
D=$(cd "$(dirname "$0")" && pwd)
PY=mirror.gcr.io/library/python:3.12-slim
ALP=mirror.gcr.io/library/alpine:3.20
mkdir -p "$OUT"
res() { printf 'LIM %s %s %s\n' "$1" "$2" "$(printf '%s' "$3" | tr '\r\n' '  ')" | tee -a "$OUT/limits.txt"; }
info() { res INFO "$1" "$2"; }
chk() { if [ "$2" = 1 ]; then res PASS "$1" "$3"; else res FAIL "$1" "$3"; fi; }  # name, 1 = ok, detail
fl() { awk "BEGIN { exit !($1) }"; }  # float test

cleanup() {
  for c in wl-oom-a wl-oom-stats wl-cpu wl-warn wl-key wl-noise; do "$PODMAN" rm -f "$c" >/dev/null 2>&1; done
  for v in wl-oom-vol wl-oom-pc; do "$PODMAN" volume rm -f "$v" >/dev/null 2>&1; done
  "$EXE" stop >/dev/null 2>&1
}
trap cleanup EXIT

# LIMITS_PROFILE_IDLE=1 (a diagnosis run): runsc gets --profile, and a busy idle sample before a cpu row takes a 5 s CPU profile
# of the Sentry into $OUT (what the engine does between rows; node engine-linux-idle-sentry-cpu).
[ "${LIMITS_PROFILE_IDLE:-}" = 1 ] && export RUNSC_EXTRA_FLAGS="${RUNSC_EXTRA_FLAGS:-} --profile"
if ! timeout 300 "$EXE" start; then res FAIL engine-start "exit $?"; exit 0; fi
st=$("$EXE" status); echo "$st"
sock=$(echo "$st" | sed -n 's/.*DOCKER_HOST=unix:\/\/\([^ ]*\).*/\1/p' | head -1)
[ -n "$sock" ] || { res FAIL engine-start "no socket in the status output"; exit 0; }
export CONTAINER_HOST=unix://$sock
for c in wl-oom-a wl-oom-stats wl-cpu wl-warn; do "$PODMAN" rm -f "$c" >/dev/null 2>&1; done

for img in "$PY" "$ALP"; do
  ok=0; for _ in 1 2 3; do timeout 300 "$PODMAN" pull -q "$img" >/dev/null 2>&1 && { ok=1; break; }; sleep 10; done
  [ $ok = 1 ] || { res FAIL "pull-$(basename "$img")" "pull of $img failed"; exit 0; }
done

b64f() { tr -d '\r' < "$D/$1" | base64 -w0; }
# Helpers go into the container as base64, so no bind mount is needed. run_py <file> <python args> [run args...]
run_py() { local f=$1 a=$2; shift 2; timeout 300 "$PODMAN" run --rm "$@" "$PY" sh -c "echo $(b64f "$f") | base64 -d >/tmp/p.py && exec python -u /tmp/p.py $a" 2>&1; }
run_sh() { local f=$1; shift; timeout 300 "$PODMAN" run --rm "$@" "$ALP" sh -c "echo $(b64f "$f") | base64 -d >/tmp/wl.sh && sh /tmp/wl.sh" 2>&1; }
status_of() { "$PODMAN" inspect --format '{{.State.Status}}' "$1" 2>&1; }
# wait_exit <name> <seconds>: until the container has stopped; returns 1 on timeout.
wait_exit() {
  local d=$(( $(date +%s) + $2 )) s
  while [ "$(date +%s)" -lt "$d" ]; do
    s=$(status_of "$1"); case $s in exited|stopped|dead) return 0 ;; esac
    sleep 2
  done
  return 1
}
# MemUsage text of podman stats ("512.3MB / 1.074GB") to MB of the first number.
to_mb() { echo "$1" | awk '{ v = $1 + 0; u = $1; sub(/^[0-9.]+/, "", u); if (u ~ /^[Gg]/) v *= 1024; else if (u ~ /^[Kk]/) v /= 1024; else if (u ~ /^B/) v /= 1048576; printf "%.0f", v }'; }

# --- guest view
mi=$("$PODMAN" run --rm "$ALP" grep -E '^(MemTotal|MemAvailable)' /proc/meminfo 2>&1 | tr -s ' \n' ' ')
info guest-meminfo "$mi"

# --- (a) --memory 256m: an allocator past the limit is killed, the engine survives
b=$(b64f alloc.py)
"$PODMAN" run -d --name wl-oom-a --log-driver k8s-file --memory 256m "$PY" sh -c "echo $b | base64 -d >/tmp/a.py && exec python -u /tmp/a.py 1024" >/dev/null 2>&1; rc=$?
if [ $rc != 0 ]; then chk memory-limit-enforced 0 "podman run --memory 256m exit $rc"; else
  wait_exit wl-oom-a 180; ended=$?
  logs=$("$PODMAN" logs wl-oom-a 2>&1)
  ex=$("$PODMAN" inspect --format '{{.State.ExitCode}}' wl-oom-a 2>&1); oom=$("$PODMAN" inspect --format '{{.State.OOMKilled}}' wl-oom-a 2>&1)
  peak=$(echo "$logs" | sed -n 's/^ALLOC \([0-9]*\).*/\1/p' | sort -n | tail -1); peak=${peak:-0}
  echo "$logs" > "$OUT/oom-a.log"
  if [ "$ex" = 137 ] && [ "$oom" = true ] && [ "$peak" -lt 400 ]; then ok=1; else ok=0; fi
  chk memory-limit-enforced $ok "peak ALLOC $peak MB, exit $ex, OOMKilled $oom, timed out $ended (want exit 137, OOMKilled true, below 400 MB)"
fi
"$PODMAN" rm -f wl-oom-a >/dev/null 2>&1
o=$(timeout 120 "$PODMAN" run --rm "$ALP" echo ok 2>&1)
[ "$o" = ok ] && ok=1 || ok=0
chk engine-works-after-oom $ok "podman run --rm alpine echo ok -> [$o]"

# --- memory.current follows what a container allocated (1 GB under 2 GB), and reads fast
o=$(run_py cgalloc.py 1024 --memory 2g); rc=$?
row=$(echo "$o" | grep -E '^CG 1024 [0-9]+ [0-9.]+' | head -1)
cur=$(echo "$row" | awk '{ if (NF >= 4) printf "%.0f", $3 / 1048576; else print -1 }'); ms=$(echo "$row" | awk '{ if (NF >= 4) print $4; else print -1 }')
if [ $rc = 0 ] && [ "$cur" -ge 900 ] && [ "$cur" -le 1400 ] && fl "$ms >= 0 && $ms < 50"; then ok=1; else ok=0; fi
chk memory-current-tracks $ok "exit $rc; at 1024 MB allocated memory.current $cur MB, read in $ms ms"

# --- what must not be killed under --memory 256m: file write/copy/read (page cache), a sparse 4 GB mapping
"$PODMAN" volume rm -f wl-oom-vol >/dev/null 2>&1
o=$(run_sh filecopy.sh --memory 256m -v wl-oom-vol:/d); rc=$?
if [ $rc = 0 ] && echo "$o" | grep -q 'FILECOPY ok'; then ok=1; else ok=0; fi
chk memory-file-copy-not-killed $ok "exit $rc; $o"
"$PODMAN" volume rm -f wl-oom-vol >/dev/null 2>&1
o=$(run_py sparse.py "" --memory 256m); rc=$?
if [ $rc = 0 ] && echo "$o" | grep -q 'SPARSE ok'; then ok=1; else ok=0; fi
chk memory-sparse-not-killed $ok "exit $rc; $o"

# --- podman stats shows a container's memory (512 MB held)
b=$(b64f cgalloc.py)
"$PODMAN" run -d --name wl-oom-stats --memory 1g "$PY" sh -c "echo $b | base64 -d >/tmp/p.py && exec python -u /tmp/p.py 512 120" >/dev/null 2>&1
seen=0; d=$(( $(date +%s) + 90 ))
while [ "$(date +%s)" -lt "$d" ]; do "$PODMAN" logs wl-oom-stats 2>&1 | grep -q CAPREACHED && { seen=1; break; }; sleep 2; done
s=$("$PODMAN" stats --no-stream --format '{{.MemUsage}}' wl-oom-stats 2>&1); mb=$(to_mb "$s")
[ $seen = 1 ] && [ "${mb:-0}" -ge 400 ] && ok=1 || ok=0
chk memory-stats $ok "podman stats MemUsage [$s] with 512 MB held (reached: $seen)"
"$PODMAN" rm -f wl-oom-stats >/dev/null 2>&1

# --- no charge left behind: /libpod_parent's memory.current once the containers above are gone
o=$(run_sh tree.sh -v /sys/fs/cgroup:/h:ro)
pc=$(echo "$o" | sed -n 's/^PARENT \([0-9]*\).*/\1/p'); pc=$(awk -v b="${pc:--1}" 'BEGIN { printf "%.1f", b / 1048576 }')
fl "$pc >= 0 && $pc < 64" && ok=1 || ok=0
chk memory-no-leak $ok "after rm: /libpod_parent memory.current $pc MB [$o]"

# --- pids: --pids-limit 20 stops forks
o=$(run_sh pids.sh --pids-limit 20)
n=$(echo "$o" | sed -n 's/^PIDS \([0-9]*\).*/\1/p'); n=${n:--1}
[ "$n" -ge 0 ] && [ "$n" -lt 20 ] && ok=1 || ok=0
chk pids-limit-enforced $ok "$n of 50 background sleeps started with --pids-limit 20; $o"

# --- cpuset: one CPU for nproc
o=$(timeout 120 "$PODMAN" run --rm --cpuset-cpus 0 "$ALP" nproc 2>&1)
[ "$o" = 1 ] && ok=1 || ok=0
chk cpuset-nproc $ok "--cpuset-cpus 0: nproc prints [$o] ($(nproc) host CPUs)"

# --- blkio and the warnings for flags that are accepted but not enforced (one stderr line each from the Sentry)
get_out() { timeout 120 "$PODMAN" run --rm "$@" 2>&1; }
o=$(get_out --blkio-weight 300 "$ALP" echo ok)
echo "$o" | grep -qx ok && ok=1 || ok=0
chk blkio-weight-starts $ok "podman run --blkio-weight 300 -> [$o]"
o=$(get_out --blkio-weight 300 "$ALP" true)
echo "$o" | grep -qF 'gvisor-windows: --blkio-weight is not enforced' && ok=1 || ok=0
chk warn-blkio $ok "podman run --blkio-weight 300: [$o]"
o=$(get_out --memory-reservation 64m "$ALP" true)
echo "$o" | grep -qF 'gvisor-windows: --memory-reservation is not enforced' && ok=1 || ok=0
chk warn-reservation $ok "podman run --memory-reservation 64m: [$o]"
o=$(get_out "$ALP" echo hi)
[ "$o" = hi ] && ok=1 || ok=0
chk warn-none $ok "podman run --rm alpine echo hi: [$o]"
o=$(get_out --memory 256m --cpus 1 --pids-limit 50 "$ALP" echo hi | grep -v swap)
[ "$o" = hi ] && ok=1 || ok=0
chk warn-none-enforced $ok "podman run --memory 256m --cpus 1 --pids-limit 50 (all enforced): [$o]"

# --- keyrings: every container start and exec takes a session keyring; the Sentry used to keep them all, and the 201st failed
# with "join keyctl: Disk quota exceeded" (keyring = false was the workaround until ADR 0023).
"$PODMAN" rm -f wl-key >/dev/null 2>&1
"$PODMAN" run -d --name wl-key "$ALP" sleep 600 >/dev/null 2>&1
bad=0; first=""
for i in $(seq 250); do o=$("$PODMAN" exec wl-key true 2>&1) || { bad=$((bad + 1)); [ -n "$first" ] || first="exec $i: $o"; }; done
for i in $(seq 30); do o=$("$PODMAN" run --rm "$ALP" true 2>&1) || { bad=$((bad + 1)); [ -n "$first" ] || first="run $i: $o"; }; done
"$PODMAN" rm -f wl-key >/dev/null 2>&1
[ $bad = 0 ] && ok=1 || ok=0
chk keyring-no-quota $ok "250 podman exec and 30 podman run --rm: $bad failed${first:+; first: $first}"

# --- keyrings in the Sentry: 250 processes each join a new session keyring and exit; Linux frees each keyring when its last
# process is gone, so none fails (node sentry-keyring-release; the Sentry kept them all and the 201st failed with EDQUOT).
o=$(run_py keyjoin.py 250)
set -- $(echo "$o" | sed -n 's/^KEYJOIN //p')
[ "${1:-}" = 250 ] && [ "${2:-}" = 0 ] && ok=1 || ok=0
chk keyring-session-release $ok "250 joins of a new session keyring, one process each: $(echo "$o" | tr '\n' ' ')"

# --- no zombies in the engine after the containers and execs above (node engine-zombie-conmon): conmon double-forks, so each
# container's and exec session's conmon ends as a child of the engine's pid 1, which must reap it (ADR 0024: catatonit; Podman as
# pid 1 left one zombie per container and exec). Exec sessions' conmon lives 300 s after the exec (exit_command_delay), so only
# zombies count, not live processes.
sleep 5
o=$(run_sh zombies.sh --pid host)
set -- $(echo "$o" | sed -n 's/^ZOMBIES \([0-9]*\) \([0-9]*\).*/\1 \2/p')
[ "${1:-x}" = 0 ] && ok=1 || ok=0
chk engine-no-zombies $ok "after 250 podman exec, about 290 podman run --rm and 250 processes in one container: ${1:--} zombies of ${2:--} processes in the engine (want 0); $(echo "$o" | tr '\n' ' ')"

# --- CPU caps (gated within 10 % of the cap; uncapped rows are printed only). Host CPU is the utime+stime of all processes of this uid (the engine's own included), so the
# idle rate measured before the container starts is subtracted.
tck=$(getconf CLK_TCK); uidn=$(id -u)
ticks() { # [snapshot file]: sum of utime+stime (clock ticks) over this uid's processes; vanished ones are skipped. With a file, also
  # writes "pid ppid comm ticks" per process there (for top_delta).
  local s=0 p l c f=${1:-}
  [ -n "$f" ] && : > "$f"
  for p in /proc/[0-9]*; do
    [ -O "$p" ] || continue
    l=$(cat "$p/stat" 2>/dev/null) || continue
    c=${l#*(}; c=${c%%)*}; c=${c// /_}
    l=${l##*) }; set -- $l
    [ $# -ge 13 ] || continue
    s=$(( s + ${12} + ${13} ))
    [ -n "$f" ] && echo "${p#/proc/} $2 $c $(( ${12} + ${13} ))" >> "$f"
  done
  echo "$s"
}
top_delta() { # snapshot a, snapshot b, seconds: the 6 processes that used most CPU in between, "comm:pid(ppid)=cores"
  awk -v t="$tck" -v dt="$3" 'NR == FNR { a[$1] = $4; next } { d = $4 - ($1 in a ? a[$1] : 0); if (d > 0) printf "%d %s:%s(%s)=%.3f\n", d, $3, $1, $2, d / t / dt }' "$1" "$2" |
    sort -rn | head -6 | cut -d' ' -f2- | tr '\n' ' '
}
now_ns() { date +%s%N; }
sleep_until() { # t0 (ns), seconds after it
  local r=$(( $2 * 1000 - ($(now_ns) - $1) / 1000000 ))
  [ "$r" -gt 0 ] && sleep "$(awk -v r="$r" 'BEGIN { print r / 1000 }')"
}
profile_idle() { # name: 5 s CPU profile of the engine's Sentry, and its goroutines, while it is busy between rows
  local st="${XDG_DATA_HOME:-$HOME/.local/share}/podman-portable/instances/default/engine.json" runsc id
  runsc=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["runsc"])' "$st" 2>/dev/null) || return
  id=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$st")
  mapfile -t fl_ < <(python3 -c 'import json,sys; print("\n".join(json.load(open(sys.argv[1])).get("flags") or []))' "$st")
  timeout 30 "$runsc" "${fl_[@]}" debug --profile-cpu="$OUT/idle-$1.cpu.pprof" --duration=5s "$id" >/dev/null 2>"$OUT/idle-$1.err"
  timeout 30 "$runsc" "${fl_[@]}" debug --stacks "$id" >"$OUT/idle-$1.stacks.txt" 2>>"$OUT/idle-$1.err"
  info "idle-profile-$1" "Sentry busy between rows (idle sample $idle cores): profile $(stat -c %s "$OUT/idle-$1.cpu.pprof" 2>/dev/null || echo none) bytes, stacks $(wc -l <"$OUT/idle-$1.stacks.txt" 2>/dev/null) lines"
}
cpu_once() { # name, procs, cpus, script: one measured row; sets cores, want, log, d, busy (the engine's own work during it)
  local name=$1 procs=$2 c=$3 py=${4:-cpuwork.py} extra=() w1 w2 t1 t2 a b idle dt stat pa
  [ -n "$c" ] && extra=(--cpus "$c")
  # 26 s runs measured over 5 to 23 s, as the Windows check: over 6 s a capped burst at an edge moved the reading by up to 10 %
  # (cpu-cap-2-0.5: 0.510 to 0.553 over six runs whose charge was exactly 0.50; ci 49687547921).
  pa="$procs 26"; [ "$py" = syswork.py ] && pa=26
  local i0 i1 ti0 ti1
  local sd; sd=$(mktemp -d)
  # Idle baseline: the engine keeps working for a while after the previous row (its Sentry used 0.13 to 0.36 cores in the 5 s
  # before sys-cap-1-0.5, ci 49664962074), which a single sample subtracts at random. Wait until a 3 s sample is quiet (at most
  # 0.06 cores, up to 180 s: after the keyring section's 280 starts and execs the engine stayed busy over 60 s, ci 49696830087) and
  # subtract that one.
  local settle=0 s0
  while :; do
    s0=$(now_ns); i0=$(ticks "$sd/i0"); ti0=$(( (s0 + $(now_ns)) / 2 )); sleep 3; s0=$(now_ns); i1=$(ticks "$sd/i1"); ti1=$(( (s0 + $(now_ns)) / 2 ))
    idle=$(awk -v d=$(( i1 - i0 )) -v t="$tck" -v ns=$(( ti1 - ti0 )) 'BEGIN { printf "%.4f", d / t / (ns / 1e9) }')
    settle=$((settle + 3))
    if [ "${LIMITS_PROFILE_IDLE:-}" = 1 ] && [ "$settle" = 3 ] && ! fl "$idle <= 0.06"; then profile_idle "$name"; fi
    if fl "$idle <= 0.06" || [ "$settle" -ge 180 ]; then break; fi
  done
  "$PODMAN" rm -f wl-cpu >/dev/null 2>&1
  local bb; bb=$(b64f "$py")
  "$PODMAN" run -d --name wl-cpu "${extra[@]}" "$PY" sh -c "echo START \$(grep charge_k_ /sys/fs/cgroup/cpu.stat | tr '\n' ' '); echo $bb | base64 -d >/tmp/p.py && python -u /tmp/p.py $pa; grep -E 'usage_usec|nr_periods|nr_throttled|throttled_usec|charge_' /sys/fs/cgroup/cpu.stat" >/dev/null 2>&1
  t0=$(now_ns)
  # Each /proc scan takes a while on a busy host (up to 0.6 s with 4 busy processes on 4 vCPUs) and reads processes one after
  # another; its time is the scan's midpoint, not its end (ci 49677247142: cpu-cap-4-1.5 read 1.688 over a 5.35 s window).
  sleep_until "$t0" 5; s0=$(now_ns); a=$(ticks "$sd/a"); t1=$(( (s0 + $(now_ns)) / 2 ))
  sleep_until "$t0" 23; s0=$(now_ns); b=$(ticks "$sd/b"); t2=$(( (s0 + $(now_ns)) / 2 ))
  dt=$(awk -v a="$t1" -v b="$t2" 'BEGIN { printf "%.3f", (b - a) / 1e9 }')
  cores=$(awk -v d=$(( b - a )) -v t="$tck" -v dt="$dt" -v idle="$idle" 'BEGIN { printf "%.3f", d / t / dt - idle }')
  wait_exit wl-cpu 60
  log=$("$PODMAN" logs wl-cpu 2>&1 | tr '\n' ' ')
  "$PODMAN" rm -f wl-cpu >/dev/null 2>&1
  want=$procs; [ -n "$c" ] && want=$(awk -v c="$c" -v p="$procs" 'BEGIN { print (c < p) ? c : p }')
  local what="$procs busy processes"; [ "$py" = syswork.py ] && what="a loop of system calls (getppid)"
  local top="top idle [$(top_delta "$sd/i0" "$sd/i1" 3)] top run [$(top_delta "$sd/a" "$sd/b" "$dt")]"; rm -rf "$sd"
  # The engine's own work during the row: Sentry CPU the Sentry spent on other tasks (charge_k_sentry_seen minus _to_capped, from
  # the container's start to its end) over the row's 26 s, above the idle rate. The reading itself stays a host measurement; this
  # only says whether the host was quiet enough to read it; "-" when the Sentry charged nothing to a cap (an uncapped row) (ci 49788156022: 0.155 cores of engine work, 1.182 for 1).
  busy=$(echo "$log" | awk -v idle="$idle" '{ n = 0; for (i = 1; i < NF; i++) { if ($i == "charge_k_sentry_seen_usec") seen[n] = $(i + 1); if ($i == "charge_k_sentry_to_capped_usec") { cap[n] = $(i + 1); n++ } } }
    END { if (n < 2 || cap[n - 1] == cap[0]) { print "-"; exit } printf "%.3f", ((seen[n - 1] - seen[0]) - (cap[n - 1] - cap[0])) / 26e6 - idle }')
  d="${c:+--cpus $c }with $what: $cores cores of host CPU over ${dt} s (idle $idle subtracted after ${settle} s of settling, want $want; engine work beside it $busy cores); $log; $top; host nproc $(nproc)"
}
retried=0
cpu_run() { # name, procs, cpus ("" for uncapped), [script: cpuwork.py (default) or syswork.py, one process of system calls]
  local name=$1 procs=$2 c=$3 py=${4:-cpuwork.py} cores want log d busy try
  # A capped row is void when the engine did more than 0.05 cores of its own work beside it; it is measured again after waiting for
  # quiet, up to 3 times, and fails if it is still void (a constantly busy engine is a defect too). Retries are counted.
  for try in 1 2 3; do
    cpu_once "$name" "$procs" "$c" "$py"
    [ -z "$c" ] || [ "$busy" = - ] || fl "$busy <= 0.05" && break
    [ "$try" = 3 ] && break
    retried=$((retried + 1)); info "$name-void-$try" "engine work beside the row $busy cores (over 0.05), measured again: $d"
  done
  # Gated: a capped container gets its cap within 10 %, as on Linux and on the Windows engine, with one or several busy processes
  # and with system calls (node engine-linux-cpu-cap-undershoot: the tick throttle gave 0.40 and 0.33 cores for 0.5, run 47218246948;
  # charging run time, ADR 0061, 0.445 with four processes). The charge has to come from host CPU clocks (gvisor-windows ADR 0064):
  # cpu.stat charge_app_usec (the stubs' CPU) above 0 and no failed clock read.
  if [ -z "$c" ]; then info "$name" "$d"
  else
    local app errs
    app=$(echo "$log" | sed -n 's/.*charge_app_usec \([0-9]*\).*/\1/p'); errs=$(echo "$log" | sed -n 's/.*charge_clock_errors \([0-9]*\).*/\1/p')
    fl "$cores >= $want * 0.9 && $cores <= $want * 1.1" && [ "${app:-0}" -gt 0 ] && [ "${errs:-1}" = 0 ] && ok=1 || ok=0
    { [ "$busy" = - ] || fl "$busy <= 0.05"; } || ok=0
    chk "$name" $ok "$d (gate: 90 to 110 % of want, charge_app_usec above 0, charge_clock_errors 0, engine work beside it at most 0.05 cores after up to 3 tries)"
  fi
}
for procs in 1 2 4; do
  for c in 0.5 1.5; do cpu_run "cpu-cap-$procs-$c" "$procs" "$c"; done
  cpu_run "cpu-free-$procs" "$procs" ""
done
# System calls: the Sentry's time for them (and the stub's waiting) is host CPU too and must count against the cap.
cpu_run "sys-cap-1-0.5" 1 0.5 syswork.py
cpu_run "sys-free-1" 1 "" syswork.py
info cpu-rows-retried "$retried capped cpu rows were measured again because the engine was busy beside them"

# --- A capped busy container next to an uncapped loop of system calls: the neighbour's Sentry work is not the capped container's,
# so neither its throttle charge nor its cpu.stat may include it (gvisor-windows ADR 0064, 0065; sweep 49596566466 showed 1.36 cores
# of usage for --cpus 1.5 with 1 process while the engine was busy). cpuwin.py (the sweep's) reads usage_usec, user_usec and
# system_usec of its own cgroup over 18 s; gated: usage and its user part within 90-110 % of want, no failed clock read.
noisy_run() { # name, procs, cpus
  local name=$1 procs=$2 c=$3 o v u s e want sb
  "$PODMAN" rm -f wl-noise >/dev/null 2>&1
  sb=$(b64f syswork.py)
  "$PODMAN" run -d --name wl-noise "$PY" sh -c "echo $sb | base64 -d >/tmp/p.py && exec python -u /tmp/p.py 40" >/dev/null 2>&1
  sleep 3
  o=$(run_py cpuwin.py "$procs" --cpus "$c")
  "$PODMAN" rm -f wl-noise >/dev/null 2>&1
  set -- $(echo "$o" | sed -n 's/^CPUWIN \([0-9.]*\) user \([0-9.]*\) system \([0-9.]*\) errors \(.*\)$/\1 \2 \3 \4/p')
  v=${1:--1} u=${2:--1} s=${3:--1} e=${4:--}
  want=$(awk -v c="$c" -v p="$procs" 'BEGIN { print (c < p) ? c : p }')
  fl "$v >= $want * 0.9 && $v <= $want * 1.1 && $u >= $want * 0.9 && $u <= $want * 1.1" && [ "$e" = 0 ] && ok=1 || ok=0
  chk "$name" $ok "--cpus $c, $procs busy, next to an uncapped getppid loop: cpu.stat usage $v cores (user $u, system $s), clock errors $e (want $want; gate: usage and user 90-110 %); $(echo "$o" | tr '\n' ' ' | cut -c1-200)"
}
noisy_run "noisy-cap-1-0.5" 1 0.5
noisy_run "noisy-cap-1-1.5" 1 1.5

# --- report-only: what a 2 GB write and read on a volume leaves behind, host side and guest side
snap() { # one line: host RSS of this uid's processes, their RssShmem, host Shmem/MemAvailable, guest Cached/Shmem/MemAvailable (MB)
  local rss shm hs ha g
  rss=$(ps -u "$uidn" -o rss= | awk '{ s += $1 } END { printf "%d", s / 1024 }')
  shm=$(cat /proc/[0-9]*/status 2>/dev/null | awk -v uid="$uidn" '/^Uid:/ { u = $2 } /^RssShmem:/ { if (u == uid) s += $2 } END { printf "%d", s / 1024 }')
  hs=$(awk '/^Shmem:/ { printf "%d", $2 / 1024 }' /proc/meminfo); ha=$(awk '/^MemAvailable:/ { printf "%d", $2 / 1024 }' /proc/meminfo)
  g=$(timeout 120 "$PODMAN" run --rm "$ALP" grep -E '^(Cached|Shmem|MemAvailable)' /proc/meminfo 2>&1 | awk '{ printf "%s%d ", $1, $2 / 1024 }')
  echo "rss=$rss rssShmem=$shm hostShmem=$hs hostAvail=$ha guest[${g% }]"
}
"$PODMAN" volume rm -f wl-oom-pc >/dev/null 2>&1
pts="before: $(snap)"
o=$(timeout 600 "$PODMAN" run --rm -v wl-oom-pc:/d "$ALP" sh -c 'dd if=/dev/zero of=/d/f bs=1M count=2048 2>/dev/null; sync; cat /d/f >/dev/null; echo done' 2>&1)
t0=$(now_ns); pts="$pts | end: $(snap)"
for at in 15 30 60; do sleep_until "$t0" "$at"; pts="$pts | ${at}s: $(snap)"; done
info file-cache "2 GB written and read on a volume (out [$o]), MB: $pts"
"$PODMAN" volume rm -f wl-oom-pc >/dev/null 2>&1
