# 0020. A stale temp dir that cannot be removed never fails the store

- Status: Accepted (owner did not object, 2026-12-09)
- Date: 2026-12-09

## Context
c/storage deletes a layer by renaming it into `overlay/tempdirs/temp-dir-<id>` and removing that dir. The removal can fail, and a later store open retries it in `RecoverStaleDirs` (`internal/tempdir`). That function returns the removal error, and the overlay driver fails its init with it ("overlay: recover stale temp dirs: ... directory not empty"). So one dir that cannot be removed makes every later Podman call fail, `podman info` included (exit 125), until someone deletes it by hand. On Windows it happened after an apt upgrade inside a container (node engine-win-store-stale-tempdir).

That cause was in the engine: a rename between two hard links of one file dropped a name from the Sentry's cache, and it is fixed in gvisor-windows. But the host can keep any file of the store undeletable: an antivirus or indexer holding it open, or a delete pending on it. With the engine stopped, the goupx workload plants a temp dir with one file held open without sharing and one file delete-pending. The engine then did not start at all (workloads 48359705954, check `store-stale-tempdir-recovery`). Podman 6.2.0 has no setting for this.

## Decision
`engine/podman-stale-tempdirs.patch` changes `RecoverStaleDirs`, and `engine/build-podman.sh` applies it beside the ADR 0018 patch.
- A stale dir it cannot remove is renamed to `stale-<id>` in the same folder, with a warning. If that rename is refused too (Windows refuses to rename a folder with an open file below it), the dir is left in place with a warning and tried again at the next store open.
- The dir's lock file is still released and deleted.
- The function no longer returns removal errors. It still fails when the tempdirs folder cannot be listed.
- Each call also removes the `stale-*` dirs it can, so a dir moved aside goes away once whatever held it lets go.

## Consequences
- The store opens with a leftover dir. Its space is used until the dir can be removed, which then happens at an engine start (each store open), with no user action.
- A dir that stays undeletable costs one failed removal per store open, logged at debug level for `stale-*` and as a warning for a dir that could not be moved.
- The patch is carried, like ADR 0018's, until c/storage does the same; it is rebased when it stops applying after an `engine/IMAGE` bump.
