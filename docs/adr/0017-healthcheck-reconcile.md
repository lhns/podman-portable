# 0017. The healthcheck loop also reconciles with the running containers

- Status: Accepted
- Date: 2026-12-05
- Supersedes: in ADR 0011, "it reads `podman events` for container starts" as the only way to find containers, and the idle cost of one `podman events` process

## Context
The loop of ADR 0011 started a scheduler only for the start events its `podman events` reader delivered. CI run 47475508103 left a container `starting` for 60 s. App-check then started 16 health-checked containers at once (run 47515385863), and 4 to 14 per leg stayed `starting` on every Linux and Windows leg. The loop's log showed the reader alive but never delivering their start events; every miss came while other containers' probes were running.
In that run the live reader delivered none of about 50 such starts, each during a probe, and the original symptom (`hcbad` starting for 60 s) reproduced on Windows. The engine logs events to a file (`events_logger = "file"`, no journald). In the green run 47519757862 the start of every container the reconcile caught was in that file, which fits "written but not delivered". It does not prove it, because a start still queued behind the event path's one-at-a-time handling looks the same. The mechanism inside Podman's file follower is open. nxadm/tail's half-line path, which sends a fragment and seeks to the end, is unlikely but not excluded.

## Decision
Beside the events reader, the loop reconciles every 5 s. It finds the running containers in `/proc`: each has a conmon process `... -c <id> ...`, read with shell builtins only. It starts a scheduler for each container that has no live one (lock dir `/run/podman-healthcheck/<id>` holding the scheduler's pid). Podman is asked once per container: a container without a healthcheck is marked (`.none-<id>`), and the mark goes when the container stops running. The events stream stays as the fast path. A scheduler still ends on any failed check of the container's state. The next reconcile replaces it if the container runs, so transient podman errors and stop/start races heal too.
The first version ran `podman ps` every 5 s. The hcidle workload measures engine CPU over 120 s windows with the reconcile on and off. Windows counts the CPU of a job object that holds runsc.exe and all its stubs; Linux counts utime+stime of the engine user's processes. In runs 47522431709 and 47524302387, `podman ps` cost 0.021 to 0.045 cores with no container and 0.027 to 0.051 with 3 health-checked containers on Windows, and 0.015 and 0.035 on Linux. That is over the 1 % budget.
The loop logs to the engine log: the events reader's errors and each reconcile catch. It uses no process substitution, because the Windows engine has no `/dev/fd`. `/run/podman-healthcheck/.reconcile-off` pauses the reconcile; it exists only for that measurement.

## Consequences
- Every started container with a healthcheck gets probes within its interval plus at most 5 s.
- Idle cost: one `podman events` process plus a builtin-only scan of `/proc` every 5 s. In runs 47527025935 and 47528912089 the reconcile cost -0.006 to +0.004 cores on Windows (native, rewrite, rewrite-fxsave), within noise, and 0.0001 (no container) and 0.003 (3 health-checked containers) on Linux.
- The reconcile depends on conmon's `-c <id>` argument, which has to be kept up with when `engine/IMAGE` is bumped, as does the inspect format.
- CI checks it on Linux and Windows: app-check starts 16 health-checked containers at once, restarts one, and starts 4 right after an engine start. ADR 0011's "no healthcheck check in CI" for Linux no longer holds. Runs 47527022822 (ci) and 47527025935 (compose) are green, and the reconcile caught 2 to 13 dropped starts per leg.
