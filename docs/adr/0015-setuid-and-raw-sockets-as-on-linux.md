# 0015. The engine honors setuid bits and CAP_NET_RAW as Linux does

- Status: Accepted (owner, 2026-12-02: every isolation gap against Podman on Linux is fixed)
- Date: 2026-12-02

## Context
runsc defaults differ from Linux in two places the isolation probes measured (ci/isolation-probes, both engines, all modes): a setuid-root binary run by uid 1000 stays at euid 1000 (runsc ignores setuid and setgid bits unless `--allow-suid`), and `--privileged` containers lack CAP_NET_RAW (runsc removes it from every process unless `--net-raw`). Podman on Linux gives euid 0 and the full capability set. Images rely on both: `sudo`, `su`, `ping`, packet tools.

## Decision
The launcher starts runsc with `--allow-suid --net-raw` on Windows and Linux (`linuxParityFlags`).

## Consequences
- Containers behave as under Podman on Linux. `no-new-privileges` still blocks the elevation (probe `suid.nnp`), and Podman's default capability set has no CAP_NET_RAW, so default containers are unchanged (`caps.default.*`); only containers given CAP_NET_RAW or `--privileged` can open raw sockets, on the Sentry's own network stack.
- gVisor's defense-in-depth defaults are given up for compatibility; the sandbox boundary is unchanged.
