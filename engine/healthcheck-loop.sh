#!/bin/bash
# Runs container healthchecks in the engine (ADR 0011, ADR 0017). Podman schedules them with systemd timers and, without
# systemd, never runs them, so a healthcheck stayed "starting" forever and `compose up --wait` / depends_on: service_healthy hung.
# One scheduler per running container with a healthcheck: every interval it calls `podman healthcheck run`, which owns
# start-period, retries, status and on-failure actions, as the systemd timer would (the startup check's interval first, if any).
# Two ways to find containers: the `podman events` stream (fast) and a reconcile over the running containers every 5 s, because the
# stream drops start events while other podman processes write to the event file (ADR 0017).
# Log lines "healthcheck-loop ..." go to stderr, i.e. the engine log.
dir=/run/podman-healthcheck
mkdir -p "$dir"
log() { echo "healthcheck-loop $(date +%T.%3N) $*" >&2; }
# Waits without starting a process: an exec every few seconds kept the Sentry from going idle, so it never released the
# file cache (workload oom, file-cache-returned, rewrite modes). A read with a timeout on a FIFO that nobody writes is a
# builtin; the FIFO is opened read-write by this shell, so it never sees EOF.
rm -f "$dir/.tick"; mkfifo "$dir/.tick" 2>/dev/null && exec {tick}<>"$dir/.tick"
nap() { if [[ -n ${tick:-} ]]; then read -r -t "$1" -u "$tick" _; else sleep "$1"; fi; }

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
  local id=$1 src=$2 iv siv need out rc
  mkdir "$dir/$id" 2>/dev/null || return 0
  # The regular interval, then the startup check's interval and successes when there is one (--health-startup-cmd).
  out=$(podman inspect --format '{{if .Config.Healthcheck}}{{if .Config.Healthcheck.Test}}{{.Config.Healthcheck.Interval}}{{end}}{{end}} {{if .Config.StartupHealthCheck}}{{.Config.StartupHealthCheck.Interval}} {{.Config.StartupHealthCheck.Successes}}{{end}}' "$id" 2>"$dir/$id/err"); rc=$?
  set -- $out; iv=$1 siv=$2 need=$3
  if [[ $rc != 0 || -z $iv || $iv == 0s || $iv == 0 ]]; then
    # No healthcheck: marked, so the reconcile asks once. A failed inspect is retried by the next reconcile.
    [[ $rc == 0 ]] && : > "$dir/.none-$id"
    [[ $rc != 0 && $src == reconcile ]] && log "$src ${id:0:12}: inspect rc=$rc $(head -c 300 "$dir/$id/err" | tr '\n' ' ')"
    rm -rf "$dir/$id"; return 0
  fi
  [[ $siv == 0s || $siv == 0 ]] && siv=
  log "$src ${id:0:12}: scheduled every $iv${siv:+, startup check every $siv until it passes}"
  iv=$(secs "$iv")
  [[ -n $siv ]] && siv=$(secs "$siv")
  ((${need:-0} < 1)) && need=1
  (
    # As Podman's timers: the startup check every startup interval until it has passed `need` times (podman healthcheck run picks
    # the startup or the regular check itself), then the regular one. A restart (the startup check's retries ran out) starts over,
    # as Podman resets its startup state then.
    n=0 last= started= ok=0 cur=$iv
    [[ -n $siv ]] && cur=$siv
    while :; do
      nap "$cur"
      # A container with a startup check is inspected before each probe (a restart starts the startup check over: StartedAt).
      # Without one, the probe is one podman process: healthcheck run exits 0 (healthy) or 1 (unhealthy, starting, or stopped
      # while it ran), and only another code (125: not running, removed, paused, no healthcheck) is checked with inspect
      # (Podman 6.2.0 cmd/podman/healthcheck/run.go, libpod/healthcheck.go: a container that is not running fails before the
      # exec, with no effect on its health log). An inspect before every probe was a third of its cost (hcidle 49771775924:
      # 94 of 247 ms native, 123 of 376 ms rewrite, 141 of 419 ms rewrite-fxsave).
      t0=${EPOCHREALTIME/./}
      if [[ -n $siv ]]; then
        st=$(podman inspect --format '{{.State.Running}} {{.State.StartedAt}}' "$id" 2>&1); rc=$?
        # Stopped, removed, or an inspect error: end here; the reconcile starts a new scheduler if the container runs.
        if [[ $st != true\ * ]]; then log "${id:0:12}: scheduler stops after $n probes: running=[$(echo "$st" | head -c 200 | tr '\n' ' ')] rc=$rc"; break; fi
        if [[ -n $started && ${st#true } != "$started" ]]; then ok=0 cur=$siv; log "${id:0:12}: restarted, startup check again"; fi
        # A scheduler that replaces one (the reconcile) keeps the regular interval if the startup check passed in this run of the
        # container: .passed-<id> holds the StartedAt it passed in (Podman's inspect does not show StartupHCPassed).
        if [[ -z $started && -e $dir/.passed-$id ]]; then p=; read -r p < "$dir/.passed-$id"; [[ $p == "${st#true }" ]] && cur=$iv; fi
        started=${st#true }
      fi
      t1=${EPOCHREALTIME/./}
      out=$(podman healthcheck run "$id" 2>&1); rc=$?; n=$((n + 1))
      t2=${EPOCHREALTIME/./}
      if [[ -z $siv && $rc != 0 && $rc != 1 ]]; then
        st=$(podman inspect --format '{{.State.Running}}' "$id" 2>&1)
        if [[ $st != true ]]; then log "${id:0:12}: scheduler stops after $((n - 1)) probes: probe rc=$rc, running=[$(echo "$st" | head -c 200 | tr '\n' ' ')]"; break; fi
      fi
      # What a probe costs (node engine-win-healthcheck-probe-cost): the first 5 probes and every 50th.
      ((n <= 5 || n % 50 == 0)) && log "${id:0:12}: probe $n timing inspect $(((t1 - t0) / 1000)) ms, healthcheck run $(((t2 - t1) / 1000)) ms"
      [[ $rc != "$last" ]] && log "${id:0:12}: probe $n rc=$rc $(echo "$out" | head -c 200 | tr '\n' ' ')"
      last=$rc
      if [[ -n $siv && $cur == "$siv" && $rc == 0 ]] && ((++ok >= need)); then
        cur=$iv; printf '%s\n' "$started" > "$dir/.passed-$id"; log "${id:0:12}: startup check passed, every $iv s now"
      fi
    done
    rm -rf "$dir/$id"
  ) &
  echo "$!" 2>/dev/null > "$dir/$id/pid"
}

# Reconcile: every running container needs a scheduler, or a mark that it has no healthcheck. Running containers are found
# in /proc (each has a conmon "... -c <id> ..."), with shell builtins only: a podman ps every 5 s cost the idle engine
# 1.5 to 5 % of a core (workload hcidle). Podman is called once per container, by schedule(); the idle loop starts no process.
reconcile() {
  local p a prev id
  local -A seen
  while true; do
    # $dir/.reconcile-off pauses it: the idle-cost measurement (workload hcidle) compares on and off.
    if [[ ! -e $dir/.reconcile-off ]]; then
      seen=()
      for p in /proc/[0-9]*; do
        id= prev= a=
        # comm first, so only conmon's cmdline is read: a cmdline read copies from the process's memory, and a container's
        # process should not pay for the scan (suspected in oom cpu-cap-4-0.5 at 0.55 to 0.56 cores).
        read -r a 2>/dev/null < "$p/comm"; [[ $a == conmon ]] || continue
        { while IFS= read -r -d '' a; do [[ $prev == -c ]] && { id=$a; break; }; prev=$a; done; } 2>/dev/null < "$p/cmdline"
        [[ -n $id && -z ${seen[$id]} ]] || continue
        seen[$id]=1
        [[ -e $dir/.none-$id ]] && continue  # inspected before: no healthcheck
        if [[ -d $dir/$id ]]; then
          a=
          [[ -e $dir/$id/pid ]] && read -r a < "$dir/$id/pid"
          [[ -z $a ]] && continue  # being scheduled
          kill -0 "$a" 2>/dev/null && continue
          log "reconcile ${id:0:12}: scheduler $a is gone"; rm -rf "$dir/$id"
        fi
        schedule "$id" reconcile
      done
      for p in "$dir"/.none-* "$dir"/.passed-*; do [[ -e $p && -z ${seen[${p##*/.*-}]} ]] && rm -f "$p"; done
    fi
    nap 5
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
