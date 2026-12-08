# 0011. The engine runs container healthchecks itself

- Status: Accepted; partly superseded by ADR 0017 (how containers are found)
- Date: 2026-12-02

## Context
Podman schedules healthchecks with transient systemd timers (`libpod/healthcheck_linux.go`); without systemd it creates none and has no fallback. The engine has no systemd, so every healthcheck stayed `starting`: `docker compose up --wait` and `depends_on: condition: service_healthy` hung (workloads run 46766779028, checks `healthcheck-runs` and `stack-healthy`). Running `podman healthcheck run` by hand flipped the container to healthy.

## Decision
The engine's start command (Windows and Linux) also starts `podman-healthcheck-loop` (`engine/healthcheck-loop.sh`, baked into the engine root) beside `podman system service`. It reads `podman events` for container starts. For each started container with a healthcheck interval it runs `podman healthcheck run` every interval until the container stops. Podman keeps owning start-period, retries, status and on-failure actions.

## Consequences
- Healthchecks behave as on a systemd host: compose's `service_healthy` and `--wait` work, and so do `podman ps` health columns.
- Idle cost is one `podman events` process. Each running container with a healthcheck adds one podman call per interval.
- Interval timing is approximate: sleeps in whole seconds, plus the time a check takes. Startup healthchecks (`--health-startup-cmd`) are left to `podman healthcheck run`'s handling.
- CI shows it on Windows (workloads run 46794922755, all modes); the Linux engine gets the same command but has no healthcheck check in CI yet.
- The engine image changes (cache key), and the loop has to keep up with Podman's inspect format when `engine/IMAGE` is bumped.
