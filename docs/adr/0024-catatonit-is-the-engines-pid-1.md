# 0024. catatonit is the engine's pid 1, so conmon is reaped

- Status: Accepted (owner, 2026-12-18)
- Date: 2026-12-16

## Context
- The engine's process ran `sh -c '...; exec podman system service ...'`, so the Podman API service was the engine's pid 1 on both engines (`cmd/podman-portable/spec_linux.go`, `spec_windows.go`).
- conmon double-forks: the monitor of each container and each exec session is reparented to pid 1 and ends there. Podman does not reap processes it did not start: `podman system service` only runs `servicereaper`, which waits for the pids registered with `AddPID` (rootless network helpers; Podman v6.2.0 `cmd/podman/system/service_abi_linux.go`, `go.podman.io/common/pkg/servicereaper`), and nothing in Podman sets a child subreaper.
- So every container and exec left a zombie conmon for the engine's life: 45 zombies after 46 containers in one engine (teardown run 49855160080, `ps` in the engine). Each is a pid and a task in the Sentry, which the Sentry's CPU clock ticker walks every tick.
- On a systemd host stock Podman's conmon ends as a child of systemd (pid 1, or the user's `systemd --user`, a subreaper for rootless), which reaps it.
- The engine image has catatonit (Podman uses it for `run --init` and the pause process; `engine/build-image.sh` checks for it, ADR 0008 keeps it).

## Decision
- The engine's shell ends with `exec catatonit -- podman system service ...` (`engineServiceExec` in `cmd/podman-portable/spec.go`, both engines). catatonit is pid 1: it reaps every orphan and forwards signals to Podman, and exits with Podman's status.
- catatonit is found on `PATH`, else at `/usr/libexec/podman/catatonit`, where Fedora's package puts it.

## Consequences
- Gated: `engine-no-zombies` in limits-linux (after the keyring section's 250 execs and 280 runs) and in the Windows oom workload (after 20 execs and 20 runs): no zombie in the engine.
- The background helpers (`podman-restart-on-start`, `podman-healthcheck-loop`) are now children of catatonit instead of Podman; nothing depended on their parent.
- Stopping the engine is unchanged: the runtime signals pid 1, catatonit passes the signal to Podman.
- One more process in the engine (catatonit, a few hundred KB).
