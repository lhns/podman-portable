# 0018. Podman's state database in WAL mode with synchronous=NORMAL

- Status: Accepted
- Date: 2026-12-08

## Context
Each `podman run` makes 33 disk flushes, all from libpod's SQLite state database (`db.sql`): rollback journal, `_sync=FULL`, 11 transactions of 3 syncs each (gvisor-windows `docs/results/3zf-run-hotspot.md`). A flush costs 6.5 ms on the CI runner and 100 to 590 ms on a slow disk, which is seconds per run. Podman 6.2.0 fixes the options at compile time (`sqliteOptionSynchronous = "&_sync=FULL"`, no journal mode option in `libpod/sqlite_state.go`) and offers no setting. The vendored mattn/go-sqlite3 sets `PRAGMA journal_mode` only when `_journal_mode` is given and always sets `PRAGMA synchronous` from `_sync`. Owner decision of 2026-12-08: patch Podman.

## Decision
`engine/podman-sqlite-wal.patch` changes `_sync=FULL` to `_sync=NORMAL` and adds `&_journal_mode=WAL` to the options. `engine/build-image.sh` builds Podman again inside the pinned image (`engine/build-podman.sh`) from the tag the image reports, applies the patch, and builds with the tags, ldflags, Go version and cgo settings that `go version -m /usr/bin/podman` shows for the packaged binary. It replaces `/usr/bin/podman` and fails when the patch does not apply or when the new binary's build tags, shared libraries or `podman --version` differ. The patch is carried until upstream makes the options configurable; a bump of `engine/IMAGE` rebuilds it at the new tag, and the patch is rebased if it stops applying.

## Consequences
- An existing store converts to WAL when the new engine first opens it, and stays WAL: the journal mode is persistent in the file. An older engine opening it keeps WAL, with `_sync=FULL`.
- WAL with `synchronous=NORMAL` stays consistent after a crash. After an OS crash or power loss the last transactions can be lost (a container just created may be missing). CI kills the engine process (runsc, and with it the sandbox's kernel) in the middle of a create loop and checks that every container whose command succeeded is listed after the next start (workloads job `walflush`, `ci/wal-flush-test.ps1`). Power loss is untested.
- Checkpoints still sync, so the flush count per run is lower, not zero; `walflush` prints it for this build and for v0.7.0.
- `db.sql-wal` and `db.sql-shm` sit beside `db.sql` while the engine runs. The state database needs working shared-memory mapping on the store's file system (the engine's own storage, not a share).
- We ship a Podman binary built by us, not the package's. Its inputs are the pinned image's own checks above, so it differs from the package only in this patch.

## Measured (2026-12-08)
- Workloads run 48074286824, job `walflush`, one runner: data-sync flushes per `podman run` 0 with this build against 33 with v0.7.0 (one `FlushFileBuffers` per run in both); wall time per run 680 against 974 ms. No checkpoint synced within the 10 runs: `db.sql-wal` grew to 1.5 MB (SQLite checkpoints at about 4 MB, with a sync).
- Crash test: the engine killed after 371 successful create/run commands left `db.sql-wal` of 4.2 MB and `db.sql-shm`; after the next start all 371 containers were listed (372 with the one in flight) and a new `podman run` worked.
- SQLite's WAL on the engine's host folder (gvisor-windows results 3zf, runs 48049079635 and 48068050075): concurrent writer processes and a reader, a writer killed in a running 50M-row transaction (rolled back, integrity ok) and a writer running while runsc.exe was killed hard (integrity ok, no committed row missing), with a rollback-journal control.
- Gates on the branch: ci 48074278316 and isolation-probes 48074296252 green; in workloads 48074286824 `walflush` and the rest passed except two rows unrelated to the database: cpu `vector-state`/`binary-v512` in rewrite-fxsave (upper vector registers, runner CPU) and oom `cpu-cap-4-0.5` (0.551 cores against 0.5 +-10%).
