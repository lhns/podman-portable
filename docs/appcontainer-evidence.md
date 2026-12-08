# AppContainer stubs: evidence for the default

Question: can the next release run the engine's stub processes as AppContainers (`WINSTUB_SANDBOX=appcontainer`, gvisor-windows ADR 0050) instead of lockdown (ADR 0040)? The owner said yes, as the next release's change, once there is evidence. This page is the podman-portable part of that evidence. The default is not changed here.

Verdict so far: every podman-portable gate passes with AppContainer stubs on, except one gated SQLite row in one job. That row is still being checked (see SQLite below). The isolation probes are the same as under lockdown in every Windows column, and container networking works.

## How it was run
- Branch `ac-evidence`: pin-post070 (gvisor-windows f9723f2bc4) plus a `sandbox` input on `ci`, `isolation-probes`, `workloads` and `workloads-agent-workspace`. The runtime is the same as pin-post070's.
- `ci/sandbox-variant.ps1 -Set` makes `WINSTUB_SANDBOX` a machine variable before the standard user's test starts. A plain job variable would not reach it, because `run-as-standard-user.ps1` gives the user its own environment. The launcher passes its environment to runsc.exe (README, "Engine settings from the environment").
- `-Check` fails a job unless the engine logs name the variant (`winstub: sandbox appcontainer`). Every Windows job of the four AppContainer runs named it, in 1 to 5 engine logs per job.
- Not covered: ci's `upgrade` job, because it first starts the v0.4.0 engine, which may not know the value. So the first engine start after an upgrade under the variant is untested.

## Comparison

| gate | lockdown (pin-post070 or control) | AppContainer (ac-evidence) | difference |
|---|---|---|---|
| ci: acceptance in 3 modes (10 steps, EXTRA checks, app check), clean-machine, isolation, store-check, Linux jobs | 47810667627 green | 47948810983 green | none |
| isolation-probes: 3 Windows modes, fill jobs, Linux targets | 47810672992 green | 47948816513 green | Windows columns identical row by row; only `info.fw.rules-count` of the Linux Podman baselines moved (198 to 181) |
| workloads: node, compose, mariadb, chromium, testcontainers, oom, cpu, probes, 3 modes | 47810680525 green | 47948822645, 47943770739: all pass | none |
| workloads: sqlite, 3 modes | 47810680525: all pass | 47943770739: all pass; 47948822645: rewrite FAIL on `sqlite-wal-control-volume` | open, see SQLite |
| workloads-agent-workspace: 5 harnesses x 3 modes, time, probe, Linux | 47935285309 green | 47948828843 green | none |
| soak native, 90 min, `--memory 256m --cpus 0.5` | control 47943792967: all pass | 47943781562: all WL checks pass | see below |
| soak rewrite and rewrite-fxsave, 20 min, limits | control 47943797763: all pass | 47943787167: all WL checks pass | see below |
| gvisor-windows merge speed gate, candidate AppContainer, base lockdown, same runner, 3 modes | | 47956511373 PASS, 0 FAIL, runner 1.01x | no measurable cost |
| dev VM app check (Java, postgres with restart and port, nginx) | PASS | PASS | this PC was too noisy to time |

The AppContainer soak runs are red only because of their "Stub sandbox variant ran" step. That step had a bug, fixed in f0318970: a wildcard path skipped the hidden AppData folder. Their uploaded engine logs show `winstub: sandbox appcontainer mitigations=1 job=1`.

Soak numbers (AppContainer against the control):

| mode | max `podman run --rm` | runsc.exe working set start / end / max | `/libpod_parent` after rm (limit 64 MB) |
|---|---|---|---|
| native (90 min) | 0.81 s / 1.24 s | 489 / 452 / 638 MB against 517 / 465 / 635 MB | 56.5 MB against 52.6 MB |
| rewrite (20 min) | 1.62 s / 1.25 s | 640 / 774 / 824 MB against 646 / 854 / 909 MB | 55.0 MB against 40.5 MB |
| rewrite-fxsave (20 min) | 1.04 s / 0.92 s | 660 / 979 / 979 MB against 634 / 836 / 836 MB | 54.2 MB against 42.9 MB |

In every mode, the AppContainer runs show no growth in the containers' charge, no OOM kill, every HTTP poll answered and no throttling. `/libpod_parent` after rm is 2 to 15 MB higher with AppContainer in all three pairs, within the limit. One pair per mode cannot tell this apart from noise.

## Isolation and networking
- No new gaps: the probe table of 47948816513 has the same accepted rows as 47810672992 (`chown.*` ok-not-kept on the Linux engine, `fill.share.api.version`) and no known defects or harness problems.
- The AppContainer denies the stub's own sockets; the Sentry does the networking, so containers keep it:
  - outbound: `info.net.egress`, `egress-first`, `dns-external`, `dns-a`, `dns-aaaa`, `tcp-ip` and `egress-ip` match Linux in all three modes;
  - between containers: `net.same-default-bridge` and `info.net.same-user` reachable; `net.cross.default`, `net.cross.isolate` and `info.net.cross-to-default` blocked, as Podman 6.2 on Linux;
  - published ports: the acceptance step and app check (postgres `SELECT 1` and nginx on 127.0.0.1, also after restarts), compose (18081) and the soak (18090, 90 of 90 polls).
- The engine's API is still unreachable from containers (the `api.*` rows, and acceptance's `api-not-reachable-from-container`).

## SQLite
- `sqlite-wal-control-volume` (WAL, two writers on a volume, gated) failed once with AppContainer: rewrite, 47948822645, 4 inserts BUSY after the 10 s timeout, 62.8 s instead of 8 to 14 s. No data was lost (integrity ok, committed rows complete). The engine log shows no stub or sandbox error. Single-writer commits on that runner were normal (26.4 ms against 13 to 28 ms elsewhere).
- The row passed in the other five AppContainer jobs and in the three lockdown jobs of 47810680525.
- Under lockdown, the ungated WAL rows on the share also got BUSY timeouts: 47810680525, and `sqlite-wal-autocommit-share` FAIL in 47314991160. The cause there is the host's flush cost (node `engine-sqlite-rollback-lock`). No lockdown run has shown the volume row failing yet.
- Paired reruns: `workloads=sqlite`, 3 modes, the same exe (`exe_run` 47948810983), four runs per arm dispatched together:
  - AppContainer: 48018674758, 48018688503, 48018702863, 48018716151
  - lockdown: 48018681254, 48018695819, 48018709638, 48018721673
- Decision rule, fixed before the results:
  - If AppContainer fails the gated volume row again while lockdown stays clean, or its failed inserts across the four host-backed WAL rows are clearly higher than lockdown's, it is a finding against the flip, to be fixed or explained first.
  - If both arms fail it at similar rates, it is the known host-flush contention and not a blocker.

## Dev VM
- Exe `dev-566791ca` (the same runtime as f0318970). Its engine logs name the variant of each arm (2026-12-08): appcontainer for the app check (00:36 to 00:50) and fsync (00:50 to 00:59), lockdown for the app check (00:59 to 01:09) and fsync (01:09 to 01:17).
- App check PASS with both variants (`vm-appcheck.ps1`).
- Container fsync against a plain Windows flush (`vm-fsync.ps1`, 5 rounds): fdatasync median 1.65x (AppContainer) against 2.79x (lockdown), fsync 2.67x against 3.5x. Both are within the noise on this busy PC (per-round 0.2x to 35x). Not a timing result.
