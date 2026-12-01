# 0010. The engine translates Windows bind paths, and auto-start keeps the share

- Status: Accepted (decided under the owner's delegation: agent-workspace workload, 2026-12-02)
- Date: 2026-12-02

## Context
- The Windows podman client turns `-v C:\a\b:/w` into `/mnt/c/a/b` itself. `docker compose` does not: docker-compose.exe sends the Windows path to the engine's Docker API as it is (`statfs /C:\a\b: no such file or directory` for long-syntax binds, `incorrect volume format` for short ones). Every compose file with a bind mount failed, agent-workspace's included (its `./agents`, `./shared` and the workspace).
- Podman's API server translates such paths itself when its machine marker says `wsl` or `hyperv` (`pkg/specgen/winpath_linux.go`). The engine's marker said `qemu`, which only switches on the gateway port forwarding. `wsl` would switch that off (`IsGvProxyBased`); `hyperv` keeps it. Nothing else in Podman 6.2 reads the type.
- A client call that finds the engine stopped starts it, but without the share: after a stop or a reboot every bind mount failed until the user ran `start --share` again.

## Decision
- The marker in the engine image is `hyperv`. The API server maps `C:\a\b` and `/c/a/b` to `/mnt/c/a/b`, as Podman's own Hyper-V machines do.
- `start` records its share in the data folder (`share`, beside `driver`). The auto-start of a client call uses it; a share folder that is gone is left out with a note on stderr.

## Consequences
- Compose files with Windows bind paths work for folders under the share. A path outside it still fails, with `statfs /mnt/c/...: no such file or directory`: the engine sees only the share (gvisor-windows ADR 0018).
- On Linux the image is the same: a bind source `/x/...` that does not exist, with a one-letter first folder, is tried as `/mnt/x/...` before it fails. Real paths are untouched.
- An explicit `start` without `--share` still starts without one and records that.
- CI: acceptance's `compose-bind-windows-path` and `autostart-keeps-share` checks; the agent-workspace workload (`.github/workflows/workloads-agent-workspace.yml`).
