# 0009. Upgrades: `upgrade`, and `start` from a newer exe

- Status: Accepted (owner decision: easy upgrades, no self-download for now)
- Date: 2026-11-29
- Refines: ADR 0001 (an exe meeting an older engine only reported it). Its "about 1 GB under `%LOCALAPPDATA%` per version" is out of date: since ADR 0008 a version is about 400 MB, and old version folders are removed.

## Context
A user downloads a new exe. Before this, `start` attached to the old engine with a note, client calls used the old engine silently, `install` had put copies in `bin` that stayed old, and old version folders piled up. `engine.json` already records what is needed to replace an engine: the runsc that started it, the share, the storage driver, the version and (Linux) runsc's flags.

## Decision
- **`podman-portable upgrade`** (Windows and Linux), under the per-user lock: unpack this version; if an engine of another version runs, stop it with the runsc recorded in `engine.json`, start this version with the recorded share, driver and NAT upstream DNS, and wait until it answers. If it does not answer, the old engine is started again from its own runsc, bundle and flags, and `upgrade` reports the failure. Then it refreshes the copies made by `install` (when `installed.json` exists) and removes old version folders. With no engine running it only unpacks, refreshes and cleans; with the same version running it says so, refreshes and cleans. Data is never touched.
- **`start` from a strictly newer exe** (semver of release versions; never when either side is a `dev-...` build, never when this one is older): when no container runs (asked of the engine's API), it does the same. With running containers it refuses, lists them and names `upgrade`, which stops them.
- **Client calls** (`podman`, `docker`) never restart the engine. When the engine is older they print one line naming `podman-portable upgrade` on stderr, only when stderr is a terminal.
- **Old-version cleanup** also runs when `start` attaches to a running engine; it keeps the folder the running engine uses.
- **No self-download.** `upgrade` works from the exe the user downloaded.

## Consequences
- An engine started by v0.4.0 can be upgraded by this exe: the state file and lock names are unchanged.
- Upgrading stops the engine, so running containers end; `start` refuses to do that silently.
- The old runsc is kept until the new engine answers, which is what makes the rollback possible; only then is its folder removed.
- CI (`upgrade` and `upgrade-linux`) installs the v0.4.0 release, makes an image, a volume and a stopped container, runs `upgrade` and checks that all of it, the share and the installed copies are right. The refusal case needs a release-like version (`ci` input `version`, e.g. `v0.4.1-ci`).
