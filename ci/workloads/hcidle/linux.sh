#!/usr/bin/env bash
# Linux twin of hcidle/run.ps1: idle CPU of the engine with the healthcheck loop's reconcile (ADR 0017) on and off, with no
# container and with 3 running health-checked containers. Engine CPU is utime+stime of this uid's processes (the runsc sandbox
# holds every engine process, so podman calls that end are counted). Prints "HCIDLE ..." lines; exit 1 when the reconcile
# costs more than 1 % of a core. Env: PODMAN (client against the started engine).
set -u
PODMAN=${PODMAN:-podman}; ALP=mirror.gcr.io/library/alpine:3.20; W=${W:-120}
tck=$(getconf CLK_TCK)
ticks() { local s=0 p l; for p in /proc/[0-9]*; do [ -O "$p" ] || continue; l=$(cat "$p/stat" 2>/dev/null) || continue; l=${l##*) }; set -- $l; [ $# -ge 13 ] && s=$(( s + ${12} + ${13} )); done; echo "$s"; }
set_reconcile() { "$PODMAN" run --rm -v /run/podman-healthcheck:/x "$ALP" sh -c "$([ "$1" = on ] && echo 'rm -f /x/.reconcile-off' || echo 'touch /x/.reconcile-off')" >/dev/null 2>&1; }
measure() { sleep 15; local a b t0 t1; t0=$(date +%s%N); a=$(ticks); sleep "$W"; b=$(ticks); t1=$(date +%s%N); awk -v d=$(( b - a )) -v t="$tck" -v ns=$(( t1 - t0 )) 'BEGIN { printf "%.4f", d / t / (ns / 1e9) }'; }
"$PODMAN" pull -q "$ALP" >/dev/null 2>&1
bad=0
for set in no-container 3-healthchecked; do
  [ $set = 3-healthchecked ] && for i in 1 2 3; do "$PODMAN" run -d --name hci$i --health-cmd true --health-interval 30s "$ALP" sleep 100000 >/dev/null 2>&1; done
  off=""; on=""
  for round in 1 2; do
    for st in off on; do set_reconcile $st; c=$(measure); echo "HCIDLE $set reconcile $st: $c cores"; [ $st = on ] && on="$on $c" || off="$off $c"; done
  done
  d=$(echo "$off|$on" | awk -F'|' '{ n = split($1, a, " "); m = split($2, b, " "); for (i = 1; i <= n; i++) x += a[i]; for (i = 1; i <= m; i++) y += b[i]; printf "%.4f", y / m - x / n }')
  ok=$(awk -v d="$d" 'BEGIN { print (d <= 0.01) ? "PASS" : "FAIL" }'); [ $ok = PASS ] || bad=1
  echo "HCIDLE reconcile-idle-$set $ok engine CPU over $W s windows, reconcile off:$off cores, on:$on cores, difference $d cores (limit 0.01)"
done
set_reconcile on
"$PODMAN" rm -f -t 0 hci1 hci2 hci3 >/dev/null 2>&1
exit $bad
