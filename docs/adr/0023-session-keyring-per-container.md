# 0023. Each container gets its own session keyring again

- Status: Proposed (worker, 2026-12-15)
- Date: 2026-12-15

## Context
- Podman on Linux gives each container and each exec a session keyring of its own (`keyring = true`, crun's `KEYCTL_JOIN_SESSION_KEYRING`), so a container cannot see the keys of the user who started it or of another container.
- The engine ran with `keyring = false` since node engine-keyring-quota: the Sentry never freed a keyring, so after about 200 container starts and execs in one engine's life every further one failed with "crun: join keyctl: Disk quota exceeded" (soak, workloads 47218265336). Without a keyring of its own a container shares the session keyring of its parent in the engine (parity audit row 27).
- gvisor-windows now frees a session keyring when the last task holding it exits or joins another (node sentry-keyring-release, branch parity-defects).

## Decision
- `keyring = false` goes from `engine/containers.conf`; Podman's default applies, as on Linux.
- This needs the gvisor-windows pin with the keyring release; with an older runsc the quota failure comes back after about 200 starts and execs.

## Consequences
- Containers get their own session keyring on both engines, as with Podman on Linux.
- CI: limits-linux `keyring-no-quota` (250 execs and 30 runs, now with keyrings on) and `keyring-session-release` (250 joins of a new keyring, Linux and Windows oom) gate it; the isolation probes' keyctl rows use the same containers.conf on the baseline.
