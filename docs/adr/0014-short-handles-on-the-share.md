# 0014. The share keeps no host handle open between calls

- Status: Accepted (owner via advisor, 2026-12-02)
- Date: 2026-12-02

## Context
- **gvisor-windows ADR 0032** parks a host file handle for about 1 s after a file's second read, write or sync.
- **The cost on a share.** While a container uses a file at least once a second, a Windows program cannot replace that file by rename (`MoveFileEx`, an editor's safe save) or open it exclusively.
- **Measured on the share** (agent-workspace run 46865469304, native mode, CI), with a container reading every 0.5 s:

  | | parked | short |
  |---|---|---|
  | safe saves refused for over 5 s | 20 of 20 | 0 of 20 |
  | agent-workspace's move onto `shared\.last-harness` | failed (the file was last written 69 s and 115 s before the end) | worked (2 s before the end) |
  | warm launch | 3.7 to 4.0 s | 3.2 to 3.6 s |

- **node and sqlite on the share** (run 46862931450) were no slower with short handles, within runner noise.
- **Where parking pays.** Parking speeds up write + sync loops (databases), and those belong on volumes, which live in the engine's store.
- **gvisor-windows ADR 0036** made parking a per-mount option (`park-handles=on|off`).

## Decision
- **The share bind gets `park-handles=off` by default** (`--share-handles short`); `--share-handles parked` opts back in. The store bind keeps runsc's default (parked).
- **The choice is recorded beside the share:** a `share-handles` file in the data folder for auto-start, and `shareHandles` in `engine.json` for upgrade.
- **A missing record means short.** This covers a data folder or an `engine.json` from a build before this ADR, so an upgrade switches such a share to short.
- **`--share-handles` is Windows-only.** The Linux launcher refuses it, since a Linux share is a plain bind mount that holds no handle.

## Consequences
- Windows editors and launchers can save files in the share while containers read them.
- A write + sync loop on the share pays an open and a close per call again (gvisor-windows results 3b and 3f). The README says that databases belong on volumes, and that `--share-handles parked` is the opt-in.
- The `--share-handles` mount option needs a runsc that has gvisor-windows ADR 0036. An older runsc ignores it with a warning and parks.
