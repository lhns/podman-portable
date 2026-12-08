# 0012. The engine serves the Podman API on /run/podman/podman.sock, linked as /var/run/docker.sock

- Status: Accepted; partly superseded by ADR 0013 (the TCP service)
- Date: 2026-12-02

## Context
Containers that talk to Docker mount the daemon's socket: Testcontainers' Ryuk, Traefik, Portainer, docker-in-docker clients. The Windows engine served the API only on TCP 8888 (relayed by runsc to the pipe), so there was no socket to mount and Ryuk never logged `Started` (workloads run 46794922755). The Linux engine had `/run/podman/podman.sock` but no `/var/run/docker.sock`.

## Decision
The engine's start command (Windows and Linux) links `/var/run/docker.sock` to `/run/podman/podman.sock` (`/run` is a tmpfs, so at every start). On Windows it also starts a second `podman system service` on that unix socket beside the TCP one; `podman system service` takes one URI only, and two services over the same store are what Podman supports. On Linux the single service already listens there. A container started with `-v /var/run/docker.sock:/var/run/docker.sock` reaches the engine. Testcontainers needs no setting: with `DOCKER_HOST` on the pipe it mounts `/var/run/docker.sock` into Ryuk by default.

## Consequences
- Same trust as Docker: a container that mounts the socket controls the engine (and, through binds, the shared folder); the socket is root-only inside the sandbox.
- The socket is not the only way in. The TCP listener on 8888 has no authentication, and a probe (acceptance `probe-api-tcp8888-reachable-from-container`, run 46857764270, all modes) shows a plain container without the socket gets `OK` from `http://10.88.0.1:8888/_ping` (the bridge gateway); `10.0.2.15` and `10.0.2.2` do not answer. So any container can already control the engine, which Podman on Linux does not allow by default. This ADR does not change that; see docs/isolation.md section 3.
- Windows: one more `podman` process in the engine (idle, no timeout, `--time=0`).
- Engine image unchanged; only the spec's start command.
- Checks: acceptance `docker-socket-mount` (all modes) and the testcontainers workload with Ryuk enabled.
