#!/bin/bash
# Runs container healthchecks in the engine (ADR 0011). Podman schedules them with systemd timers and, without systemd,
# never runs them, so a healthcheck stayed "starting" forever and `compose up --wait` / depends_on: service_healthy hung.
# One scheduler per started container with a healthcheck: every interval it calls `podman healthcheck run`, which owns
# start-period, retries, status and on-failure actions, as the systemd timer would. Idle cost: one `podman events` reader.
# Diagnostics (lines "healthcheck-loop ..." on stderr, i.e. the engine log) while a missed scheduler is investigated.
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

schedule() { # id, source (ps, event)
  local id=$1 src=$2 iv rc
  if ! mkdir "$dir/$id" 2>/dev/null; then
    [[ $src == event ]] && log "$src ${id:0:12}: scheduler already there (pid $(cat "$dir/$id/pid" 2>/dev/null))"
    return 0
  fi
  iv=$(podman inspect --format '{{if .Config.Healthcheck}}{{if .Config.Healthcheck.Test}}{{.Config.Healthcheck.Interval}}{{end}}{{end}}' "$id" 2>"$dir/$id/err"); rc=$?
  if [[ $rc != 0 || -z $iv || $iv == 0s || $iv == 0 ]]; then
    [[ $rc != 0 || $src == event ]] && log "$src ${id:0:12}: not scheduled: inspect rc=$rc interval=[$iv] $(head -c 300 "$dir/$id/err" | tr '\n' ' ')"
    rm -rf "$dir/$id"; return 0
  fi
  log "$src ${id:0:12}: scheduled every $iv"
  iv=$(secs "$iv")
  (
    n=0 last=
    while sleep "$iv"; do
      st=$(podman inspect --format '{{.State.Running}}' "$id" 2>&1); rc=$?
      if [[ $st != true ]]; then log "${id:0:12}: scheduler stops after $n probes: running=[$(echo "$st" | head -c 300 | tr '\n' ' ')] rc=$rc"; break; fi
      out=$(podman healthcheck run "$id" 2>&1); rc=$?; n=$((n + 1))
      [[ $rc != "$last" ]] && log "${id:0:12}: probe $n rc=$rc $(echo "$out" | head -c 300 | tr '\n' ' ')"
      last=$rc
    done
    rm -rf "$dir/$id"
  ) &
  echo "$!" 2>/dev/null > "$dir/$id/pid"
}

# Log-only audit: a running container with a healthcheck and no live scheduler is reported once, with what the loop saw of it.
audit() {
  local id st p
  while sleep 5; do
    podman ps --no-trunc --format '{{.ID}} {{.Status}}' 2>/dev/null | while read -r id st; do
      [[ $st =~ \((starting|healthy|unhealthy)\)$ ]] || continue
      p=$(cat "$dir/$id/pid" 2>/dev/null)
      [[ -n $p ]] && kill -0 "$p" 2>/dev/null && continue
      [[ -d $dir/$id && -z $p ]] && continue  # being scheduled
      [[ -e $dir/.missing-$id ]] && continue
      touch "$dir/.missing-$id"
      log "audit MISSING ${id:0:12} [$st]: lock dir $([[ -d $dir/$id ]] && echo yes || echo no), pid [$p], start event $(grep -q "$id" "$dir/.events" 2>/dev/null && echo seen || echo 'not seen')"
    done
  done
}
audit &

log "start"
while true; do
  # Containers that already run (this loop restarted) and then every start from now on.
  ids=$(podman ps -q --no-trunc 2>"$dir/.ps-err"); rc=$?
  log "ps sweep rc=$rc: $(echo $ids | wc -w) running $(head -c 300 "$dir/.ps-err" | tr '\n' ' ')"
  for id in $ids; do schedule "$id" ps; done
  log "events reader starts"
  podman events --filter type=container --filter event=start --format '{{.ID}}' 2>"$dir/.events-err" | while read -r id; do
    echo "$id" >> "$dir/.events"
    log "event start ${id:0:12}"
    schedule "$id" event
  done
  log "events reader ended rc=${PIPESTATUS[0]} $(head -c 300 "$dir/.events-err" | tr '\n' ' ')"
  sleep 2
done
