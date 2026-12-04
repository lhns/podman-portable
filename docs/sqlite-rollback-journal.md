# SQLite rollback journal with two writers: the host's commit cost, not the engine

Verdict: the `database is locked` errors of the sqlite workload are not caused by the engine. SQLite under Windows Python on the same runner disk, with no container and no gVisor, gets the same errors: 2 to 9 failed inserts out of 4000, with a rollback-journal commit costing 16 to 25 ms. At the same commit time (a 15 ms hold inside each transaction), stock rootless Podman on Linux and the Linux engine fail the same way. In the same job, an engine commit costs 0.77x to 1.08x a Windows Python commit, in all three modes, on the share and on a volume (run 47100662513). Node `engine-sqlite-rollback-lock` is closed as not a port bug. Its check stays: `delete-commit-vs-native-*` in workload `sqlitediag` fails if an engine commit costs more than 1.5 times a Windows Python commit on the same disk.

## Why two writers fail

SQLite's busy handler polls. A writer that finds the lock taken sleeps and retries, with sleeps growing to 100 ms, until `busy_timeout` (10 s) runs out. A writer looping `BEGIN IMMEDIATE; INSERT; COMMIT` releases the lock for only microseconds between two transactions, so the poller rarely gets in. The other writer only gets through when the first one finishes. Once the first writer runs longer than 10 s, the second gets one error for every 10 s it waits. Every result below fits that: errors ≈ the other writer's run time / 10 s, and the same counts appear with and without gVisor.

So whether 2 × 2000 inserts pass depends only on whether 2000 commits finish in under 10 s, that is, under 5 ms per commit. Under Windows, a rollback-journal commit with `synchronous=FULL` flushes three times (the journal twice, then the database). Unix SQLite also syncs the directory after it creates the journal. A flush on the Windows runners' disk costs 2 to 8 ms (WAL mode, one flush per commit: 2.5 to 4 ms), so no Windows program can reach 5 ms per commit there.

## Controls (workloads runs 47099283653 and 47100662513: job sqlite-linux and workload sqlitediag)

| where | rollback-journal commit, median | 2 x 2000 inserts | hold 15 ms, 2 x 1000 on tmpfs |
|---|---|---|---|
| stock Podman 5.7, Linux runner, volume / bind | 0.6 ms | pass (3-4 s) | 1 `database is locked` |
| podman-portable Linux engine, volume / share | 0.9 ms | pass | 1 `database is locked` |
| Windows Python 3.12 (SQLite 3.49.1), runner disk, no container | 16 to 25 ms (five jobs) | 2 to 9 errors in every job; on one slow runner even WAL lost 2 inserts | n/a |
| engine on Windows, volume / share (run 47100662513) | volume 17.8-19.0 ms, share 20.2-24.5 ms; native / rewrite / rewrite-fxsave: 0.79/0.84/0.77x and 0.86/1.08/0.99x of the Windows Python commit in the same job | 5-9 errors (workload sqlite) | 1 `database is locked`, all modes |

Windows Python step by step (`steps.py`, the file operations of one commit, median of 300): journal flush 5.2-8.0 ms, second journal flush 3.8-5.9 ms, database flush 2.5-3.8 ms, journal create and delete 0.4 ms. Total 13.5-20.8 ms. On Linux the same steps total 0.55 ms.

Earlier engine runs (46794922755, three modes): 15-19 ms per commit and 2-6 failed inserts. That is the native range.

The engine's profile of 1000 commits on a volume (`GVISOR_PROFSTATS`, rewrite):
- **Flushes:** 4 fdatasync per commit, which take 15.0 of its 18.5 s. The fourth, which Windows SQLite does not make, is the directory sync after the journal is created. It costs only 0.04 to 0.28 ms (gvisor-windows results 3v, workloads runs 47214308008 and 47215929375), so the 15 s are the same three file flushes Windows SQLite makes, at about 5 ms each.
- **Writes:** `WriteFile` 0.2 ms.
- **Opens and closes:** under 0.1 ms each.

No lock or host call outside the flushes is significant.

## What would help users

- WAL mode (`PRAGMA journal_mode=WAL`) passes with two writers in about 11 s, on the share and on a volume, in every mode.
- `PRAGMA synchronous=NORMAL` in rollback mode drops one journal flush.
- A longer `busy_timeout` helps as well.

## The scripts

- `ci/workloads/sqlite/sqlw.py`: an optional hold (ms) inside each transaction. The WRITER line gives the transaction time (median/p99) and the longest lock wait.
- `ci/workloads/sqlite/steps.py`: one rollback-journal commit's file operations, timed.
- `ci/workloads/sqlite/diag.sh`: one writer, then `steps.py`, in a folder.
- `ci/workloads/sqlite/linux.sh`: the cases on Linux with any podman.
- `ci/workloads/sqlitediag/`:
  - `prepare.ps1`: the Windows Python floor, run as the admin before the engine starts.
  - `run.ps1`: the hold control, commit costs, and the engine-to-native check, plus a `GVISOR_PROFSTATS` profile of 1000 commits.
- Dispatch: `gh workflow run workloads -f workloads=sqlitediag -f exe_run=<ci run> -f linux_exe_run=<ci run>`. Linux job `sqlite-linux` runs stock Podman, an strace of one commit, and the Linux engine.
