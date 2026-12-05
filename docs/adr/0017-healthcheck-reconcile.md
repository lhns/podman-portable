# 0017. The healthcheck loop also reconciles with `podman ps`

- Status: Accepted
- Date: 2026-12-05
- Supersedes: in ADR 0011, "it reads `podman events` for container starts" as the only way to find containers, and the idle cost of one `podman events` process

## Context
The loop of ADR 0011 started a scheduler only for the start events its `podman events` reader delivered. CI run 47475508103 left a container `starting` for 60 s. App-check then started 16 health-checked containers at once (run 47515385863), and 4 to 14 per leg stayed `starting` on every Linux and Windows leg. The loop's log showed the reader alive but never delivering their start events; every miss came while other containers' probes were running.
The engine logs events to a file (`events_logger = "file"`, no journald). Podman follows it with nxadm/tail v1.4.11, which on a half-written line at EOF sends the fragment and seeks to the end of the file, skipping what was appended meanwhile (`tail.go`, `tailFileSync`). Each `podman healthcheck run` appends to that file, so the more probes run, the more starts the stream loses.

## Decision
Beside the events reader, the loop runs `podman ps` every 5 s and starts a scheduler for each running container that shows a health status and has no live scheduler (lock dir `/run/podman-healthcheck/<id>` holding the scheduler's pid). The events stream stays as the fast path. A scheduler still ends on any failed check of the container's state. The next reconcile replaces it if the container runs, so transient podman errors and stop/start races heal too.

## Consequences
- Every started container with a healthcheck gets probes within its interval plus at most 5 s.
- Idle cost: one `podman events` process plus one `podman ps` every 5 s.
- The reconcile reads the health status from `podman ps`'s Status column (`Up 3 seconds (healthy)`), one more format to keep up with when `engine/IMAGE` is bumped.
- Polling alone, without the events reader, would be simpler, at the cost of up to 5 s more latency for every container. It is left as an option.
