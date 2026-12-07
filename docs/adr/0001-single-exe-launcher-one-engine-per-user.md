# 0001. One launcher exe, payload embedded, one engine per user

- Status: Accepted (owner decision on the engine model); partly superseded by ADR 0004 (the pipe name) and ADR 0002 (the release)
- Date: 2026-11-28

## Context
podman-portable runs unmodified Podman on Windows as a standard user, inside `runsc.exe` of gvisor-windows. The first form of that was a zip with PowerShell scripts. A user wants one download, one command, and an engine that is easy to reason about.

## Decision
- **One Go launcher, `podman-portable.exe`** (`cmd/podman-portable`, own `go.mod`, no import of gvisor-windows). `runsc.exe` and the engine image (`podman.erofs`) are embedded with `go:embed`, compressed with zstd (pure-Go decoder); `payload.json` carries size and SHA-256 of the unpacked files. The first `start` unpacks them to `%LOCALAPPDATA%\podman-portable\<version>\`, verifying the hash while writing; later runs reuse them when `payload.json` and the sizes match. Commands: `start`, `stop`, `status`, `logs`, `uninstall`.
- **The bundle config, mounts and runsc flags** are ported from gvisor-windows' `start-engine.ps1` (`spec.go`; ADR 0002 "Conditions of the pass" there lists why each setting exists). No debug flags. The relay of the engine's TCP port to the named pipe and the unix socket is runsc's own (`--pipe-forward`, `--unix-forward`).
- **The zip is the same launcher built without the payload**, with `runsc.exe`, `podman.erofs` and `payload.json` beside it. It uses those files in place. Same exe name, same engine, same data folder as the single exe; a second copy attaches to a running engine.
- **Dependency is one way.** `GVISOR_WINDOWS_REF` pins a gvisor-windows commit; CI checks it out to build `runsc.exe` (`GOOS=windows`, `CGO_ENABLED=0`) and to run its acceptance test (`test/e2e/podman-acceptance`). gvisor-windows never refers here. The engine image is pinned by digest in `engine/IMAGE`.
- **One sandbox per Windows user, always.** All of a user's containers run in one sandbox, which behaves like Linux Podman: containers share networks, pods, volumes and the image store, and a network can be connected to a container after it started, so only all-in-one is predictable. Multiple engines ("instances") are deliberately not offered. The name `default` is one internal constant from which the pipe (`\\.\pipe\podman-default`), data folder (`instances\default`), sandbox id (`podman-portable-default`) and connection name derive, so a flag could return later without changing them.
- **Guards against a second engine** (two Sentries on one host-folder store corrupt it): a per-user named mutex (`Global\podman-portable-<SID>`) serializes `start` from any copy of the exe; the state file `engine.json` records the runsc pid and the launcher version; the pipe name is checked as the last guard. Every route to a second engine attaches to the running one and says so, including a newer exe meeting an older engine (the message reports the version mismatch; `stop` then `start` upgrades). `uninstall` refuses while the engine runs.
- **Release:** a draft GitHub release with `podman-portable.exe`, the zip, `SHA256SUMS`, `LICENSE` and `NOTICE`. The owner publishes.

## Consequences
- The exe is several hundred MB (the image dominates; sizes are in the CI summary). Windows may scan it on first launch.
- The unpack needs about 1 GB under `%LOCALAPPDATA%` per version; `uninstall` removes it and keeps the data folder unless `--purge-data`.
- Engines of two users on one machine do not clash (mutex and folders are per user) but may fight over published host ports.
- Linux is later work; Windows-only code is in `*_windows.go`.
