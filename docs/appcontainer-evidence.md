# AppContainer stubs: evidence for the default

Question: can the next release run the engine's stub processes as AppContainers (`WINSTUB_SANDBOX=appcontainer`, gvisor-windows ADR 0050) instead of lockdown (ADR 0040)? The owner said yes, as the next release's change, once there is evidence. This page is the podman-portable part of that evidence. The default is not changed here.

Verdict: no podman-portable gate argues against the flip. Every gate passes with AppContainer stubs on. The one red row, SQLite's `sqlite-wal-control-volume`, fails under lockdown at the same rate (once in 15 jobs, against once in 18 with AppContainer); that is the known host-flush contention. The isolation probes are the same as under lockdown in every Windows column, and container networking works. Not covered: the first engine start after an upgrade.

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
| workloads: sqlite, 3 modes | 47810680525 and 4 paired runs: `sqlite-wal-control-volume` FAIL in 1 of 15 jobs (48018695819, rewrite) | 47943770739, 47948822645 and 4 paired runs: FAIL in 1 of 18 jobs (47948822645, rewrite) | none beyond noise, see SQLite |
| workloads-agent-workspace: 5 harnesses x 3 modes, time, probe, Linux | 47935285309 green | 47948828843 green | none |
| soak native, 90 min, `--memory 256m --cpus 0.5` | control 47943792967: all pass | 47943781562: all WL checks pass | see below |
| soak rewrite and rewrite-fxsave, 20 min, limits | control 47943797763: all pass | 47943787167: all WL checks pass | see below |
| gvisor-windows merge speed gate, candidate AppContainer, base lockdown, same runner, 3 modes | | 47956511373 PASS, 0 FAIL, runner 1.01x | no measurable cost |
| dev VM app check (Java, postgres with restart and port, nginx) | PASS | PASS | this PC was too noisy to time; tainted: the store's image layers had been damaged by a Windows Temp cleanup on 2026-12-05 (see below) |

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
- `sqlite-wal-control-volume` (WAL, two writers on a volume, gated) failed once with AppContainer: rewrite, 47948822645. 4 inserts got BUSY after the 10 s timeout, and the case took 62.8 s instead of 8 to 14 s. No data was lost (integrity ok, committed rows complete), and the engine log shows no stub or sandbox error.
- Decision rule, fixed before the paired results:
  - It counts against the flip if AppContainer fails the gated volume row again while lockdown stays clean, or if its failed inserts across the host-backed WAL rows are clearly higher than lockdown's.
  - If both arms fail it at similar rates, it is the known host-flush contention (node `engine-sqlite-rollback-lock`) and not a blocker.
- Paired reruns: `workloads=sqlite` in 3 modes, the same exe (`exe_run` 47948810983), four runs per arm dispatched together, 12 jobs per arm. Every engine log names its arm.
  - AppContainer: 48018674758, 48018688503, 48018702863, 48018716151.
  - Lockdown: 48018681254, 48018695819, 48018709638, 48018721673.
- Result: lockdown failed the gated row once (48018695819, rewrite, 1 insert); AppContainer did not fail it.
- Per row over the 12 paired jobs of each arm (would-FAIL counted for ungated rows; failed inserts are BUSY after 10 s, never lost data):

| row | AppContainer: fail, failed inserts, median / max time | lockdown: fail, failed inserts, median / max time |
|---|---|---|
| wal-control-volume (gated) | 0, 0, 11.2 / 18.6 s | 1, 1, 11.7 / 21.5 s |
| wal-two-writers (share) | 4, 4, 22.0 / 42.5 s | 6, 8, 23.3 / 41.5 s |
| wal-autocommit-share | 5, 5, 22.3 / 34.8 s | 6, 6, 23.8 / 30.7 s |
| delete-control-volume | 12, 43, 78.3 / 158.9 s | 12, 43, 70.4 / 119.6 s |
| delete-two-writers | 12, 61, 81.6 / 184.5 s | 12, 56, 94.2 / 140.9 s |
| delete-autocommit-share | 12, 47, 74.1 / 129.5 s | 12, 58, 89.4 / 166.9 s |
| delete-one-container-volume | 12, 45, 63.6 / 138.4 s | 12, 55, 79.4 / 132.3 s |

- Verdict under the rule: not a blocker. Both arms fail the gated row at the same low rate (1 of 18 against 1 of 15 jobs, counting the earlier runs). AppContainer has fewer failed inserts on the host-backed WAL rows (9 against 15), and the rollback-journal rows are alike. The row is a flake of the host-flush contention under either variant, so it is not a podman-portable gate that can hold the default back. It is reported here instead of being changed.

## Dev VM

> **Caveat (2026-12-09):** the dev VM runs below used a store under `%TEMP%` (`ppgv4`). A Windows Temp cleanup on 2026-12-05 23:47 deleted most unread regular files from its image layers (nginx:alpine and python:3.12-slim among them), because the engine wrote the image tar's old atime as the files' LastAccessTime. These dev VM results are therefore not valid evidence; they are to be rerun on a clean store outside `%TEMP%` before the next release verdict. CI evidence is unaffected.
- Exe `dev-566791ca` (the same runtime as f0318970). Its engine logs name the variant of each arm (2026-12-08): appcontainer for the app check (00:36 to 00:50) and fsync (00:50 to 00:59), lockdown for the app check (00:59 to 01:09) and fsync (01:09 to 01:17).
- App check PASS with both variants (`vm-appcheck.ps1`).
- Container fsync against a plain Windows flush (`vm-fsync.ps1`, 5 rounds): fdatasync median 1.65x (AppContainer) against 2.79x (lockdown), fsync 2.67x against 3.5x. Both are within the noise on this busy PC (per-round 0.2x to 35x). Not a timing result.
