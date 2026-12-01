# 0010. The engine translates Windows bind paths, the share is writable for non-root users, auto-start keeps the share

- Status: Accepted (decided under the owner's delegation: agent-workspace workload, 2026-12-02)
- Date: 2026-12-02

## Context
- The Windows podman client turns `-v C:\a\b:/w` into `/mnt/c/a/b` itself. `docker compose` does not: docker-compose.exe sends the Windows path to the engine's Docker API as it is (`statfs /C:\a\b: no such file or directory` for long-syntax binds, `incorrect volume format` for short ones). Every compose file with a bind mount failed, agent-workspace's included (its `./agents`, `./shared` and the workspace).
- Podman's API server translates such paths itself when its machine marker says `wsl` or `hyperv` (`pkg/specgen/winpath_linux.go`). The engine's marker said `qemu`, which only switches on the gateway port forwarding. `wsl` would switch that off (`IsGvProxyBased`); `hyperv` keeps it. Nothing else in Podman 6.2 reads the type.
- Files and folders Windows made have no stored owner or mode; the host-folder backend shows them as root's, 0644 and 0755 (gvisor-windows `HostFolderOptions`). A container's non-root user (agent-workspace's agent is uid 1000) could read the share but not write to it. Docker Desktop shows Windows binds as root's with 0777, and compose files written for it rely on that.
- A client call that finds the engine stopped starts it, but without the share: after a stop or a reboot every bind mount failed until the user ran `start --share` again.

## Decision
- The marker in the engine image is `hyperv`. The API server maps `C:\a\b` to `/mnt/c/a/b`, as Podman's own Hyper-V machines do. (It would also map a missing `/c/a/b`, but docker compose on Windows resolves that form itself first; CI records it, it is not supported.)
- The share is mounted with `dir-mode=0777,file-mode=0777`: what Windows made is rwx for everyone, as with Docker Desktop. Not `owner=1000:1000` (one image's uid) and not `file-mode=0666` (scripts Windows wrote would lose the exec bit). A mode or owner the guest sets is stored and kept.
- `start` records its share in the data folder (`share`, beside `driver`). The auto-start of a client call uses it; a share folder that is gone is left out with a note on stderr.

## Consequences
- Compose files with Windows bind paths work for folders under the share. A path outside it still fails, with `statfs /mnt/c/...: no such file or directory`: the engine sees only the share (gvisor-windows ADR 0018).
- On Linux the image is the same: a bind source `/x/...` that does not exist, with a one-letter first folder, is tried as `/mnt/x/...` before it fails. Real paths are untouched.
- Any container user can change any Windows-made file in the share, as on Docker Desktop. Windows' own ACLs still apply to the engine, which runs as the user.
- An explicit `start` without `--share` still starts without one and records that.
- CI: acceptance's `compose-bind-windows-path`, `share-non-root` and `autostart-keeps-share` checks; the agent-workspace workload (`.github/workflows/workloads-agent-workspace.yml`).
