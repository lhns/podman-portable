# Isolation compared with Podman on Linux

Verdict: the engine is not isolated like Podman on Linux. On Windows it is not a security boundary; resource limits are not enforced on either OS; container-to-engine and container-to-container isolation is largely untested. The owner decided on 2026-12-02 that every gap is fixed, not only reported.

Review of 2026-12-02 (coordinator with Fable). Each line says whether it was measured, read from config or docs, or untested.

## 1. Container to Windows
- Read from docs: gvisor-windows and this README say "Not a security sandbox on Windows". Linux code runs natively; its syscalls are caught by rewriting; code that jumps into an instruction's middle can still reach the Windows kernel; the engine and host folders use the user's own rights. On Linux, gVisor's Sentry is also confined by seccomp; the Windows port has nothing comparable.
- Untested: whether current builds run the stub processes with the low-integrity restricted token proven only on the dev VM (gvisor-windows ADR 0004, row S4).
- Linux engine: real gVisor, rootless (`--rootless --ignore-cgroups --platform=systrap`).
- Work: gvisor-windows node `platform-windows-security-boundary`, branch `security-boundary`.

## 2. Resource limits
- Measured: `--memory 256m` is accepted and ignored (`cgroups = "disabled"` in `engine/containers.conf`); a container without a limit took 11 GB of host memory while runsc.exe's own counters showed about 0.56 GB (workloads run 46782600538).
- Read from config, not measured: `--cpus`, `--cpuset-cpus`, `--pids-limit`, block I/O limits are ignored the same way; no disk quota for the store or the share.
- Work: node `engine-memory-limit-not-enforced`, branch `adr-memory-limit` (ADR, then the fix).

## 3. Container to container and to the engine
- Fixed (ADR 0013, gvisor-windows ADR 0037): the engine's API was on `tcp://0.0.0.0:8888` inside the sandbox without authentication, and every container reached it: at 10.88.0.1:8888 from the default network, at its gateway (10.89.1.1) from a user-defined one, at 127.0.0.1 and 10.0.2.15 from `--network host` (run 46862536858, all three modes). Now Podman serves only `/run/podman/podman.sock` (linked as `/var/run/docker.sock`) and runsc relays the pipe and the host socket to it; the required acceptance check `api-not-reachable-from-container` proves none of those addresses answers (run 46882565454). As in Docker and Podman on Linux, a container that mounts the socket controls the engine.
- Measured: compose service names work; Chromium's user-namespace sandbox works inside a container.
- Untested: process visibility between containers, separation of two podman networks, crun's seccomp profile, `--cap-drop`, `--read-only`, `no-new-privileges`, `--privileged`, `--user`, user namespaces, ulimits.
- Work: node `ci-isolation-probes`, branch `isolation`.

## Network and storage toward Windows
- Read from gvisor-windows ADR 0014: outbound traffic leaves as the Windows user (internet and LAN); host loopback is off; published ports are `127.0.0.1` and TCP only. The engine's pipe and socket are for the current user only (CI isolation test: a second user cannot reach the engine or its data).
- Read from config: a container sees only the store and the share; the share is writable for every container (modes 0777, ADR 0010).
- Untested: a Windows junction inside the share that points outside it; `..` traversal; hard links; a full disk.
