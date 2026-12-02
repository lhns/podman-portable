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
- Fix (branch `adr-memory-limit` in both repos, gvisor-windows ADR 0038, Proposed; merges after the release). The engine enables cgroups.
  - memory: the Sentry charges memory at allocation and OOM-kills at `memory.max`: `--memory 256m` allocating 1 GB ends with exit 137 and OOMKilled true in 5 to 6 s, and the engine keeps working; `memory.current` 1029 MB at 1024 MB allocated, read in 0.2 to 0.4 ms; a 1 GB file copy and a sparse 4 GB mapping are not killed; `podman stats` 542.6MB.
  - cpu (Windows): each cgroup with a CPU setting gets a Windows job over its stub processes. `--cpus 0.5` and `1.5` with one and four busy processes stay within ±5 % of the cap in all modes; `--cpuset-cpus 0` gives `nproc` 1 and at most one core. Not in the job: the Sentry's own system-call work (a `getppid` loop under `--cpus 0.5` kept 0.5 cores in the guest, while runsc.exe used 7 to 8.5 s of CPU over 12 s). `--cpu-shares` is set as a job weight but had no effect on the CI runners (400 against 800: ratios 0.86 to 1.28). On Linux the Sentry's tick throttle applies (approximate; not measured there).
  - File cache: bounded (a quarter of physical memory by default, `RUNSC_FILE_CACHE_MAX`) and returned when the engine goes quiet; 60 s after a container wrote and read 2 GB, host commit is back within -193 to +234 MB of before (it stayed +1.9 GB on main).
  - Not enforced, and not warned about (stock Podman has no route for such a warning): block I/O limits, `--memory-reservation`. No default memory limit per container, as Docker.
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
