# 0017. The healthcheck loop also reconciles with `podman ps`

- Status: Accepted
- Date: 2026-12-05
- Supersedes: in ADR 0011, "it reads `podman events` for container starts" as the only way to find containers, and the idle cost of one `podman events` process

## Context
The loop of ADR 0011 started a scheduler only for the start events its `podman events` reader delivered. CI run 47475508103 left a container `starting` for 60 s. App-check then started 16 health-checked containers at once (run 47515385863), and 4 to 14 per leg stayed `starting` on every Linux and Windows leg. The loop's log showed the reader alive but never delivering their start events; every miss came while other containers' probes were running.
In that run the live reader delivered none of about 50 such starts, each during a probe, and the original symptom (`hcbad` starting for 60 s) reproduced on Windows. The engine logs events to a file (`events_logger = "file"`, no journald). In the green run 47519757862 the start of every container the reconcile caught was in that file, which fits "written but not delivered". It does not prove it, because a start still queued behind the event path's one-at-a-time handling looks the same. The mechanism inside Podman's file follower is open. nxadm/tail's half-line path, which sends a fragment and seeks to the end, is unlikely but not excluded.

## Decision
Beside the events reader, the loop runs `podman ps` every 5 s and starts a scheduler for each running container that shows a health status and has no live scheduler (lock dir `/run/podman-healthcheck/<id>` holding the scheduler's pid). The events stream stays as the fast path. A scheduler still ends on any failed check of the container's state. The next reconcile replaces it if the container runs, so transient podman errors and stop/start races heal too.
The loop logs to the engine log: the events reader's errors and each reconcile catch. Diagnostic only, to be removed: per catch, a `podman events --stream=false` call checks whether the start event was in the file. It uses no process substitution, because the Windows engine has no `/dev/fd`.

## Consequences
- Every started container with a healthcheck gets probes within its interval plus at most 5 s.
- Idle cost: one `podman events` process plus one `podman ps` every 5 s.
- The reconcile reads the health status from `podman ps`'s Status column (`Up 3 seconds (healthy)`), one more format to keep up with when `engine/IMAGE` is bumped.
- CI checks it on Linux and Windows: app-check starts 16 health-checked containers at once, restarts one, and starts 4 right after an engine start. ADR 0011's "no healthcheck check in CI" for Linux no longer holds.
- Polling alone, without the events reader, would be simpler, at the cost of up to 5 s more latency for every container. It is left as an option.
