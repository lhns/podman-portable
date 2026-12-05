# 0017. The healthcheck loop also reconciles with `podman ps`

- Status: Accepted
- Date: 2026-12-05
- Supersedes: in ADR 0011, "it reads `podman events` for container starts" as the only way to find containers, and the idle cost of one `podman events` process

## Context
The loop of ADR 0011 started a scheduler only for the start events its `podman events` reader delivered. CI run 47475508103 left a container `starting` for 60 s. App-check then started 16 health-checked containers at once (run 47515385863), and 4 to 14 per leg stayed `starting` on every Linux and Windows leg. The loop's log showed the reader alive but never delivering their start events; every miss came while other containers' probes were running.
With a reconcile in place (run 47519757862), `podman events --stream=false` found the start event of every container the stream had missed in the event file (`events_logger = "file"`, no journald). So the events were written, and the following reader did not deliver them. The reader printed no errors. That rules out nxadm/tail's half-line path, which would have printed parse errors; the exact mechanism inside Podman's file follower is not pinned down.

## Decision
Beside the events reader, the loop runs `podman ps` every 5 s and starts a scheduler for each running container that shows a health status and has no live scheduler (lock dir `/run/podman-healthcheck/<id>` holding the scheduler's pid). The events stream stays as the fast path. A scheduler still ends on any failed check of the container's state. The next reconcile replaces it if the container runs, so transient podman errors and stop/start races heal too.
The loop logs to the engine log: the events reader's errors, each reconcile catch, and whether its start event was in the file. It uses no process substitution, because the Windows engine has no `/dev/fd`.

## Consequences
- Every started container with a healthcheck gets probes within its interval plus at most 5 s.
- Idle cost: one `podman events` process plus one `podman ps` every 5 s.
- The reconcile reads the health status from `podman ps`'s Status column (`Up 3 seconds (healthy)`), one more format to keep up with when `engine/IMAGE` is bumped.
- CI checks it on Linux and Windows: app-check starts 16 health-checked containers at once, restarts one, and starts 4 right after an engine start. ADR 0011's "no healthcheck check in CI" for Linux no longer holds.
- Polling alone, without the events reader, would be simpler, at the cost of up to 5 s more latency for every container. It is left as an option.
