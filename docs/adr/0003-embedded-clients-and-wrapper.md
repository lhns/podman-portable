# 0003. The stock clients are embedded; the launcher is also `podman` and `docker`

- Status: Accepted (owner request: one binary with everything)
- Date: 2026-11-28

## Context
Using the engine needed a separate podman remote client and Docker CLI, plus a connection set up by hand (and a compose plugin folder for `docker compose`).

## Decision
- The payload carries the unmodified stock clients, pinned by URL and SHA-256 in `clients/CLIENTS`: the Podman 6.2.0 remote client and docker compose (as the provider of `podman compose`), per platform. There is no Docker CLI (owner decision): `docker` is Podman's docker-compatible name, as with the podman-docker package. `ci/fetch-clients.sh` verifies them; NOTICE records origin and licenses.
- `podman-portable podman ...` and `podman-portable docker ...` both run the embedded podman client with the same arguments (`docker compose ...` is `podman compose ...`); there is no default passthrough, because `start`, `stop` and `logs` are the launcher's. The same file acts as the client when started under the name `podman` or `docker` (argv[0], with or without `.exe`).
- The first client call starts the engine (one stderr line, nothing on stdout). The connection is passed through the environment of that call only (`CONTAINER_HOST`, `DOCKER_HOST`, which `podman compose` hands to its provider, and `PODMAN_COMPOSE_PROVIDER` naming the embedded docker-compose); the user's own client configuration is never written. Linux replaces the process (`exec`), Windows runs the client as a child with the same console and returns its exit code.
- `install` is opt-in: it copies the binary to a bin folder (Windows `%LOCALAPPDATA%\podman-portable\bin` and the user PATH; Linux `~/.local/bin`), makes `podman` and `docker` there (hard links, symlinks on Linux) and says which other `podman`/`docker` on PATH it comes before. `uninstall` removes exactly what `install` recorded.
- Downloads and CI artifacts: one downloadable per platform, named like the release asset; hand-offs between jobs are `tmp-*` with one day of retention.

## Consequences
- The binaries grow by the three clients (about 100 MB uncompressed per platform, less compressed).
- Updating a client means changing `clients/CLIENTS` (new URL and hash), which is a visible, reviewed change.
- The zip build has no `install` (its payload must stay beside the exe), but `podman-portable podman ...` works from the zip folder.
