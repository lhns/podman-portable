# 0013. The engine's API is served on a unix socket only

- Status: Accepted (owner, 2026-12-02: like Podman on Linux, no TCP listener)
- Date: 2026-12-02
- Supersedes the second service of ADR 0012 (the socket and its docker.sock link stay)

## Context
The Windows engine served Podman's unauthenticated API on `tcp://0.0.0.0:8888` inside the sandbox, because runsc's pipe and host-socket forwarders could only dial a guest TCP port. Every container reached it at its network's gateway (10.88.0.1:8888, 10.89.1.1:8888 on a user-defined network) and a `--network host` container at 127.0.0.1 and 10.0.2.15 (ci run 46862536858, all three modes): any container controlled the engine and, through binds, the share. On Linux the API is a unix socket that no container reaches unless it mounts it.

## Decision
- The engine runs one `podman system service` on `unix:///run/podman/podman.sock` (still linked as `/var/run/docker.sock`); no TCP listener.
- runsc relays `\\.\pipe\podman-portable-<user>` and the host unix socket to that socket: `--pipe-forward=/run/podman/podman.sock:<pipe>`, `--unix-forward=/run/podman/podman.sock:<path>` (gvisor-windows ADR 0037, an in-Sentry connect per host connection).
- Required acceptance check `api-not-reachable-from-container`: every probed address from the default network, a user-defined one and the host network gives a line, none answers.

## Consequences
- Needs a gvisor-windows with the socket forward target (branch `api-unix-forward`); an older runsc rejects the flags at start.
- One podman process less in the engine than ADR 0012.
- A container that mounts the socket still controls the engine, as with Docker and Podman on Linux.
