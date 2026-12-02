# 0012. The engine serves the Podman API on /run/podman/podman.sock, linked as /var/run/docker.sock

- Status: Accepted
- Date: 2026-12-02

## Context
Containers that talk to Docker mount the daemon's socket: Testcontainers' Ryuk, Traefik, Portainer, docker-in-docker clients. The Windows engine served the API only on TCP 8888 (relayed by runsc to the pipe), so there was no socket to mount and Ryuk never logged `Started` (workloads run 46794922755). The Linux engine had `/run/podman/podman.sock` but no `/var/run/docker.sock`.

## Decision
The engine's start command (Windows and Linux) links `/var/run/docker.sock` to `/run/podman/podman.sock` (`/run` is a tmpfs, so at every start). On Windows it also starts a second `podman system service` on that unix socket beside the TCP one; `podman system service` takes one URI only, and two services over the same store are what Podman supports. On Linux the single service already listens there. A container started with `-v /var/run/docker.sock:/var/run/docker.sock` reaches the engine. Testcontainers needs no setting: with `DOCKER_HOST` on the pipe it mounts `/var/run/docker.sock` into Ryuk by default.

## Consequences
- Same trust as Docker: a container that mounts the socket controls the engine (and, through binds, the shared folder). Nothing is added or hidden; the socket is root-only inside the sandbox, so containers use it as root or with a matching group.
- Windows: one more `podman` process in the engine (idle, no timeout, `--time=0`).
- Engine image unchanged; only the spec's start command.
- Checks: acceptance `docker-socket-mount` (all modes) and the testcontainers workload with Ryuk enabled.
