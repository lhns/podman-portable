# Isolation compared with Podman on Linux

Verdict: the engine is not isolated like Podman on Linux. On Windows it is not a security boundary; resource limits are not enforced on either OS; container-to-engine and container-to-container isolation is largely untested. The owner decided on 2026-12-02 that every gap is fixed, not only reported.

Review of 2026-12-02 (coordinator with Fable). Each line says whether it was measured, read from config or docs, or untested.

## 1. Container to Windows
- Read from docs: gvisor-windows and this README say "Not a security sandbox on Windows". Linux code runs natively; its syscalls are caught by rewriting; code that jumps into an instruction's middle can still reach the Windows kernel; the engine and host folders use the user's own rights. On Linux, gVisor's Sentry is also confined by seccomp; the Windows port has nothing comparable.
- Untested: whether current builds run the stub processes with the low-integrity restricted token proven only on the dev VM (gvisor-windows ADR 0004, row S4).
- Linux engine: real gVisor, rootless (`--rootless --ignore-cgroups --platform=systrap`).
- Work: gvisor-windows node `platform-windows-security-boundary`, branch `security-boundary`.

## 2. Resource limits
- Measured on main: `--memory 256m` is accepted and ignored (`cgroups = "disabled"` in `engine/containers.conf`); a container without a limit took 11 GB of host memory while runsc.exe's own counters showed about 0.56 GB and the guest's MemTotal read 2 GB (workloads run 46782600538).
- Measured, every limit with cgroups enabled per container (`--cgroups=enabled`, run 46852278608): crun writes `memory.max`, `cpu.max`, `cpu.weight`, `cpuset.cpus` and `pids.max` in the Sentry's cgroup2 tree.
  - pids: enforced already (`--pids-limit 20`: 18 of 50 forks started).
  - memory: stored, not enforced (4 GB allocated under 256 MB, `memory.events` all zero); `memory.current` read 0 at any size, in 157 to 472 ms per read; `podman stats` showed 0B.
  - cpu: stored, not enforced (`--cpus 0.5`: 528 against 559 to 571 ticks for 5 s of one loop); `--cpuset-cpus 0` left `nproc` at 4.
  - io: no controller; `--blkio-weight` failed the start (`crun: open io.weight`); device limits are refused by Podman (no block devices).
  - A Windows Job object with a 1973 MB limit on runsc.exe let a container allocate 4 GB (Job peak 487 MB): the memory file's sections are not process memory, so a Job cannot cap containers.
- No disk quota for the store or the share (not probed).
- Fix (branch `adr-memory-limit` in both repos, gvisor-windows ADR 0036, Proposed): the engine enables cgroups; the Sentry charges memory at allocation and OOM-kills at `memory.max`, throttles `cpu.max`, and stores `io.weight`. oom workload on the branch (run 46877982700, native): `--memory 256m` allocating 1 GB ends with exit 137 and OOMKilled true and the engine keeps working; `memory.current` 1029 MB at 1024 MB allocated, read in 0.17 ms; a 1 GB file copy and a sparse 4 GB mapping are not killed; `podman stats` 542.6MB; pids 18 of 50; `--cpus 0.5` cuts one busy process to 0.43 of its work; `--blkio-weight` starts. Not enforced: `--cpu-shares`, `--cpuset-cpus`, block I/O. Page cache of files is not charged to a container.
- Work: node `engine-memory-limit-not-enforced`.

## 3. Container to container and to the engine
- Fixed (ADR 0013, gvisor-windows ADR 0037): the engine's API was on `tcp://0.0.0.0:8888` inside the sandbox without authentication, and every container reached it: at 10.88.0.1:8888 from the default network, at its gateway (10.89.1.1) from a user-defined one, at 127.0.0.1 and 10.0.2.15 from `--network host` (run 46862536858, all three modes). Now Podman serves only `/run/podman/podman.sock` (linked as `/var/run/docker.sock`) and runsc relays the pipe and the host socket to it; the required acceptance check `api-not-reachable-from-container` proves none of those addresses answers (run 46882565454). As in Docker and Podman on Linux, a container that mounts the socket controls the engine.
- Measured: compose service names work; Chromium's user-namespace sandbox works inside a container.
- Untested: process visibility between containers, separation of two podman networks, crun's seccomp profile, `--cap-drop`, `--read-only`, `no-new-privileges`, `--privileged`, `--user`, user namespaces, ulimits.
- Work: node `ci-isolation-probes`, branch `isolation`.

## Network and storage toward Windows
- Read from gvisor-windows ADR 0014: outbound traffic leaves as the Windows user (internet and LAN); host loopback is off; published ports are `127.0.0.1` and TCP only. The engine's pipe and socket are for the current user only (CI isolation test: a second user cannot reach the engine or its data).
- Read from config: a container sees only the store and the share; the share is writable for every container (modes 0777, ADR 0010).
- Untested: a Windows junction inside the share that points outside it; `..` traversal; hard links; a full disk.
