#!/bin/bash
# Runs container healthchecks in the engine (ADR 0011, ADR 0017). Podman schedules them with systemd timers and, without
# systemd, never runs them, so a healthcheck stayed "starting" forever and `compose up --wait` / depends_on: service_healthy hung.
# One scheduler per running container with a healthcheck: every interval it calls `podman healthcheck run`, which owns
# start-period, retries, status and on-failure actions, as the systemd timer would.
# Two ways to find containers: the `podman events` stream (fast) and a reconcile with `podman ps` every 5 s, because the
# stream drops start events while other podman processes write to the event file (ADR 0017).
# Log lines "healthcheck-loop ..." go to stderr, i.e. the engine log.
dir=/run/podman-healthcheck
mkdir -p "$dir"
log() { echo "healthcheck-loop $(date +%T.%3N) $*" >&2; }

# Go durations as podman inspect prints them (1m30s, 500ms, 2s) to whole seconds, at least 1.
secs() {
  local d=$1 t=0 n u
  while [[ $d =~ ^([0-9.]+)(h|ms|m|s|us|µs|ns)(.*)$ ]]; do
    n=${BASH_REMATCH[1]%%.*}; u=${BASH_REMATCH[2]}; d=${BASH_REMATCH[3]}
    case $u in h) t=$((t + n * 3600));; m) t=$((t + n * 60));; s) t=$((t + n));; esac
  done
  ((t < 1)) && t=1
  echo "$t"
}

# Starts the scheduler of a container unless it has one: the lock dir $dir/<id> holds the scheduler's pid.
schedule() { # id, source (event, reconcile)
  local id=$1 src=$2 iv rc
  mkdir "$dir/$id" 2>/dev/null || return 0
  iv=$(podman inspect --format '{{if .Config.Healthcheck}}{{if .Config.Healthcheck.Test}}{{.Config.Healthcheck.Interval}}{{end}}{{end}}' "$id" 2>"$dir/$id/err"); rc=$?
  if [[ $rc != 0 || -z $iv || $iv == 0s || $iv == 0 ]]; then
    # A failed inspect is retried by the next reconcile if the container still runs with a healthcheck.
    [[ $rc != 0 && $src == reconcile ]] && log "$src ${id:0:12}: inspect rc=$rc $(head -c 300 "$dir/$id/err" | tr '\n' ' ')"
    rm -rf "$dir/$id"; return 0
  fi
  if [[ $src == reconcile ]]; then
    # Diagnostic: was the start event in the event file (stream dropped it) or never written?
    log "$src ${id:0:12}: scheduled every $iv (missed by the events stream; start event in the file: $(podman events --stream=false --filter container="$id" --filter event=start --format '{{.ID}}' 2>/dev/null | grep -c "$id"))"
  else
    log "$src ${id:0:12}: scheduled every $iv"
  fi
  iv=$(secs "$iv")
  (
    n=0 last=
    while sleep "$iv"; do
      st=$(podman inspect --format '{{.State.Running}}' "$id" 2>&1); rc=$?
      # Stopped, removed, or an inspect error: end here; the reconcile starts a new scheduler if the container runs.
      if [[ $st != true ]]; then log "${id:0:12}: scheduler stops after $n probes: running=[$(echo "$st" | head -c 200 | tr '\n' ' ')] rc=$rc"; break; fi
      out=$(podman healthcheck run "$id" 2>&1); rc=$?; n=$((n + 1))
      [[ $rc != "$last" ]] && log "${id:0:12}: probe $n rc=$rc $(echo "$out" | head -c 200 | tr '\n' ' ')"
      last=$rc
    done
    rm -rf "$dir/$id"
  ) &
  echo "$!" 2>/dev/null > "$dir/$id/pid"
}

# Reconcile: every running container with a healthcheck (podman ps shows its health status) needs a live scheduler.
reconcile() {
  local id st p
  while true; do
    # Read from a file, not a pipeline: the schedulers stay children of this long-lived shell, which reaps them.
    # (No process substitution: the Windows engine has no /dev/fd.)
    podman ps --no-trunc --format '{{.ID}} {{.Status}}' > "$dir/.ps" 2>/dev/null
    while read -r id st; do
      [[ $st =~ \((starting|healthy|unhealthy)\)$ ]] || continue
      if [[ -d $dir/$id ]]; then
        p=$(cat "$dir/$id/pid" 2>/dev/null)
        [[ -z $p ]] && continue  # being scheduled
        kill -0 "$p" 2>/dev/null && continue
        log "reconcile ${id:0:12}: scheduler $p is gone"; rm -rf "$dir/$id"
      fi
      schedule "$id" reconcile
    done < "$dir/.ps"
    sleep 5
  done
}
reconcile &

log "start"
while true; do
  podman events --filter type=container --filter event=start --format '{{.ID}}' 2>&1 | while read -r l; do
    if [[ $l =~ ^[0-9a-f]{64}$ ]]; then schedule "$l" event; else log "events: $l"; fi
  done
  log "events reader ended rc=${PIPESTATUS[0]}"
  sleep 2
done
