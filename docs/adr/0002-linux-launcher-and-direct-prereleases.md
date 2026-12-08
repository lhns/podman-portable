# 0002. Linux launcher on a rootless runsc; releases are published as pre-releases

- Status: Accepted (owner decision on the release form; the Linux design follows the spike of gvisor-windows, docs/results/0e); partly superseded by ADR 0006 (the asset list)
- Date: 2026-11-28
- Supersedes: the "Release" bullet of ADR 0001 (a draft the owner publishes). The rest of ADR 0001 stands; Linux is no longer later work.

## Context
gvisor-windows' spike 0e showed that its runsc, as an unprivileged Linux user, runs the same unmodified Podman engine and passes the 10-step acceptance with the user-space NAT (`--network=windows-nat`). podman-portable can offer the same single-file engine on Linux.

## Decision
- **One Linux binary, same launcher source.** `*_linux.go` counterparts of the `*_windows.go` files; shared code (commands, payload, state, logs) is unchanged. The binary embeds runsc, its sidecars and the engine root, zstd-compressed, and unpacks them to `$XDG_DATA_HOME/podman-portable/<version>` (default `~/.local/share/...`).
- **Payload.** `runsc` and `gvisor_sentry` are built from the pinned gvisor-windows commit. The sidecars that are C code (`gvisor-sentry-prewarmer`, `gvisor-proc-umounter`, `runsc-fd-parking`) come from the official gVisor release pinned in `GVISOR_SIDECARS_RELEASE` (sha512 checked). The engine root is a **tar of the same tree as the erofs image**, extracted by the launcher into a folder: that is what the spike ran (runsc on Linux runs on a folder; erofs would need a kernel mount).
- **Rootless runsc**: `--rootless --ignore-cgroups --platform=systrap --network=windows-nat --overlay2=root:memory --in-sandbox-cgroup=v2`, upstream DNS from the host's resolv.conf (for the systemd-resolved stub, the upstreams of `/run/systemd/resolve/resolv.conf`). The launcher checks the userns sysctls and names the one to change; it never changes system settings.
- **Process model.** `start` re-executes the launcher detached as a hidden supervisor (`__serve`). It holds `engine.lock` (flock) for the engine's life, runs runsc, serves the client socket (`$XDG_RUNTIME_DIR/podman-portable/podman.sock`, else in the data folder; mode 0600 in a 0700 folder) and relays each connection into the sandbox with `runsc exec ... podman system dial-stdio` to Podman's unix socket there (no socat, no host TCP port), and cleans up when runsc ends. `stop` signals the supervisor (SIGTERM to Podman first, hard kill through `runsc kill`/`delete` after 60 s). The lock, not a pid file, is the one-engine-per-user guard.
- **Release.** `release.yml` publishes a pre-release directly (assets: `podman-portable.exe`, the zip, `podman-portable-linux-amd64`, `podman-portable-<version>-linux-amd64.tar.gz`, `SHA256SUMS`, `LICENSE`, `NOTICE`); `dry_run` stays available and defaults to false.

## Consequences
- The API is on no host port. The first design published it on 127.0.0.1, which any local user could reach; it was replaced by the exec relay before the first release. Cost: one `runsc exec` per client connection. A runsc `--unix-forward` for Linux would be cheaper and is optional follow-up work.
- The engine root overlay is in memory (`--overlay2=root:memory`), as on Windows.
- Ubuntu 24.04 and later need `kernel.apparmor_restrict_unprivileged_userns=0` (root, once) for any rootless sandbox; documented, not changed by the launcher.
- Linux CI runs the 10-step acceptance as a fresh unprivileged user against a launcher-started engine; throughput of the user-space NAT on Linux is unmeasured.
