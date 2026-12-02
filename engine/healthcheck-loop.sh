#!/bin/bash
# Runs container healthchecks in the engine (ADR 0010). Podman schedules them with systemd timers and, without systemd,
# never runs them, so a healthcheck stayed "starting" forever and `compose up --wait` / depends_on: service_healthy hung.
# One scheduler per started container with a healthcheck: every interval it calls `podman healthcheck run`, which owns
# start-period, retries, status and on-failure actions, as the systemd timer would. Idle cost: one `podman events` reader.
dir=/run/podman-healthcheck
mkdir -p "$dir"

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

schedule() {
  local id=$1 iv
  mkdir "$dir/$id" 2>/dev/null || return 0  # one scheduler per container
  iv=$(podman inspect --format '{{if .Config.Healthcheck}}{{if .Config.Healthcheck.Test}}{{.Config.Healthcheck.Interval}}{{end}}{{end}}' "$id" 2>/dev/null)
  if [[ -z $iv || $iv == 0s || $iv == 0 ]]; then rmdir "$dir/$id"; return 0; fi
  iv=$(secs "$iv")
  (
    while sleep "$iv"; do
      [[ $(podman inspect --format '{{.State.Running}}' "$id" 2>/dev/null) == true ]] || break
      podman healthcheck run "$id" >/dev/null 2>&1
    done
    rmdir "$dir/$id"
  ) &
}

while true; do
  # Containers that already run (this loop restarted) and then every start from now on.
  for id in $(podman ps -q --no-trunc 2>/dev/null); do schedule "$id"; done
  podman events --filter type=container --filter event=start --format '{{.ID}}' 2>/dev/null | while read -r id; do schedule "$id"; done
  sleep 2
done
