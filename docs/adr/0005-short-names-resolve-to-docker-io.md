# 0005. Short image names resolve to docker.io

- Status: Accepted
- Date: 2026-11-28

## Context
`podman-portable docker run -ti --rm postgres` failed with "short-name resolution enforced but cannot prompt without a TTY". Podman's default `short-name-mode = "enforcing"` asks the user which registry to use; the engine is a service without a TTY, so it can never ask. Only names in the image's alias file (`000-shortnames.conf`, e.g. `debian`) worked. A `docker` user expects `postgres` to mean `docker.io/library/postgres`.

## Decision
The engine image carries a drop-in, `/etc/containers/registries.conf.d/50-podman-portable.conf` (`engine/50-podman-portable.conf`, copied by `engine/build-image.sh`, so both OSes get it):

    unqualified-search-registries = ["docker.io"]
    short-name-mode = "permissive"

One search registry plus permissive mode resolves any short name without a prompt. The image's alias file stays and still wins for the names it lists.

## Consequences
- Unqualified names behave as with Docker. A name that exists only on another registry needs its full name.
- Permissive mode does not warn about registry spoofing; with a single search registry there is nothing to spoof between.
- Users who bring their own engine config are unaffected; this lives in the bundled engine only.
- gvisor-windows' acceptance harness uses fully qualified names and does not depend on this; the bundle sets it, the harness does not.
- CI pulls `postgres:16-alpine` and `redis` by short name, with and without `-t`, on both OSes.
