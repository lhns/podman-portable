# Isolation compared with Podman on Linux

Verdict: containers are isolated from each other and from the engine as with Podman 6.2 on Linux; the probe suite finds no gap on any target (run 46951803105, section below). On Windows the engine is still not a security boundary toward the host. Resource limits are enforced in the engine (section 2; measured on Windows). The owner decided on 2026-12-02 that every gap is fixed, not only reported.

Review of 2026-12-02 (coordinator with Fable). Each line says whether it was measured, read from config or docs, or untested.

## 1. Container to Windows
- Read from docs: gvisor-windows and this README say "Not a security sandbox on Windows". Linux code runs natively; its syscalls are caught by rewriting; code that jumps into an instruction's middle can still reach the Windows kernel; the engine and host folders use the user's own rights. On Linux, gVisor's Sentry is also confined by seccomp; the Windows port has nothing comparable.
- Untested: whether current builds run the stub processes with the low-integrity restricted token proven only on the dev VM (gvisor-windows ADR 0004, row S4).
- Linux engine: real gVisor, rootless (`--rootless --ignore-cgroups --platform=systrap`).
- Work: gvisor-windows node `platform-windows-security-boundary`, branch `security-boundary`.
- Measured with AppContainer stubs (`WINSTUB_SANDBOX=appcontainer`, gvisor-windows ADR 0050; a stub can no longer open a socket, reach host loopback or read the registry): the probe table matches lockdown in every Windows column and container networking works ([appcontainer-evidence.md](appcontainer-evidence.md)).

## 2. Resource limits
- Measured on main: `--memory 256m` is accepted and ignored (`cgroups = "disabled"` in `engine/containers.conf`); a container without a limit took 11 GB of host memory while runsc.exe's own counters showed about 0.56 GB and the guest's MemTotal read 2 GB (workloads run 46782600538).
- Measured, every limit with cgroups enabled per container (`--cgroups=enabled`, run 46852278608): crun writes `memory.max`, `cpu.max`, `cpu.weight`, `cpuset.cpus` and `pids.max` in the Sentry's cgroup2 tree.
  - pids: enforced already (`--pids-limit 20`: 18 of 50 forks started).
  - memory: stored, not enforced (4 GB allocated under 256 MB, `memory.events` all zero); `memory.current` read 0 at any size, in 157 to 472 ms per read; `podman stats` showed 0B.
  - cpu: stored, not enforced (`--cpus 0.5`: 528 against 559 to 571 ticks for 5 s of one loop); `--cpuset-cpus 0` left `nproc` at 4.
  - io: no controller; `--blkio-weight` failed the start (`crun: open io.weight`); device limits are refused by Podman (no block devices).
  - A Windows Job object with a 1973 MB limit on runsc.exe let a container allocate 4 GB (Job peak 487 MB): the memory file's sections are not process memory, so a Job cannot cap containers.
- No disk quota for the store or the share (not probed).
- Fixed (gvisor-windows ADR 0038, accepted; branches `adr-memory-limit` and `adr-memory-limit-warn`, merged 2026-12-03). The engine enables cgroups.
  - memory: the Sentry charges memory at allocation and OOM-kills at `memory.max`: `--memory 256m` allocating 1 GB ends with exit 137 and OOMKilled true in 5 to 6 s, and the engine keeps working; `memory.current` 1029 MB at 1024 MB allocated, read in 0.2 to 0.4 ms; a 1 GB file copy and a sparse 4 GB mapping are not killed; `podman stats` 542.6MB.
  - cpu (Windows): each cgroup with a CPU setting gets a Windows job over its stub processes. `--cpus 0.5` and `1.5` with one and four busy processes stay within ±5 % of the cap in all modes; `--cpuset-cpus 0` gives `nproc` 1 and at most one core. Not in the job: the Sentry's own system-call work (a `getppid` loop under `--cpus 0.5` kept 0.5 cores in the guest, while runsc.exe used 7 to 8.5 s of CPU over 12 s). `--cpu-shares` is enforced as a job weight: measured as CPU time per container, 400 against 800 split 0.44 to 0.58 (0.5 expected), without shares 0.98 to 1.02 (run 47016100213); the earlier "no effect" check compared work counts instead of CPU time and was wrong. On Linux the Sentry's tick throttle applies (approximate; not measured there).
  - File cache: bounded (a quarter of physical memory by default, `RUNSC_FILE_CACHE_MAX`) and returned when the engine goes quiet; 60 s after a container wrote and read 2 GB, host commit is back within -193 to +234 MB of before (it stayed +1.9 GB on main).
  - Not enforced, with a warning: block I/O limits and `--memory-reservation` print one line each on the container's own stderr at its first exec (`gvisor-windows: --blkio-weight is not enforced`), seen by `podman run`, `podman logs` and the Docker API (stock Podman has no route for create-time warnings). No default memory limit per container, as Docker.
- Work: node `engine-memory-limit-not-enforced`.

## 3. Container to container and to the engine
- Fixed (ADR 0013, gvisor-windows ADR 0037): the engine's API was on `tcp://0.0.0.0:8888` inside the sandbox without authentication, and every container reached it: at 10.88.0.1:8888 from the default network, at its gateway (10.89.1.1) from a user-defined one, at 127.0.0.1 and 10.0.2.15 from `--network host` (run 46862536858, all three modes). Now Podman serves only `/run/podman/podman.sock` (linked as `/var/run/docker.sock`) and runsc relays the pipe and the host socket to it; the required acceptance check `api-not-reachable-from-container` proves none of those addresses answers (run 46882565454). As in Docker and Podman on Linux, a container that mounts the socket controls the engine.
- Measured: compose service names work; Chromium's user-namespace sandbox works inside a container.
- Measured by the probe suite (section below): process and IPC visibility between containers, network separation, crun's seccomp profile, capabilities, `--read-only`, `no-new-privileges`, `--privileged`, `--user`, user namespaces, ulimits and setuid now match Podman on Linux on all targets.
- Work: node `ci-isolation-probes`, branch `isolation`.

## Network and storage toward Windows
- Read from gvisor-windows ADR 0014: outbound traffic leaves as the Windows user (internet and LAN); host loopback is off; published ports are `127.0.0.1` and TCP only. The engine's pipe and socket are for the current user only (CI isolation test: a second user cannot reach the engine or its data).
- Read from config: a container sees only the store and the share; the share is writable for every container (modes 0777, ADR 0010).
- Measured by the probe suite: junctions and symlinks out of the share, `..` traversal, hard links across the share, Windows-reserved names and a full store or share behave as on Linux (the container cannot leave the share; a full disk gives ENOSPC). With the volume filled to the last byte, `ps`, `inspect` and `logs` keep working and `create` gives ENOSPC on Linux and ours alike; `info` fails on both ("database or disk is full": Podman first records the exit code of a container that ended), and so does `version` through our remote client (run 47101464505). Filled with 1 MiB writes only, ext4 kept 188 KB free and NTFS 80 KB, enough for that record; that is why `info` answered in earlier runs (gvisor-windows results 3q). The Linux engine did not recover from a full share in v0.7.0: its Sentry kept the deleted fill files open from its dentry cache, so deleting them freed nothing (node `engine-linux-full-store-recovery`). The share is now mounted with `park-handles=off` (gvisor-windows ADR 0045) and those rows pass and are gated (gvisor-windows results 3t). The fill jobs run twice: with `--disk-reserve 0` (rows `fill.*`, as before) and with the default reserve of 256 MiB (rows `reserve.*`: the same sequence, gated like Podman on a volume with 256 MiB reserved for privileged writers, plus `reserve.share.api.run` (a `run` before the delete; `info.fill.share.api.run` with the reserve off) and `reserve.share.left` and `reserve.store.left`, which are `kept` when at least 128 MiB of the volume is still free after the container's fill; gvisor-windows ADR 0044).

## Probe results against Podman on Linux
The probe suite (`.github/workflows/isolation-probes.yml`, dispatch only, `ci/isolation-probes/`) runs one driver against rootful Podman on real Linux and against our engines. The table job fails on any gated row where a target differs from the baseline.
- Baseline: the Podman the engine ships (6.2 with netavark 2.1), run from the engine image, nested and privileged on the runner, with the engine's containers.conf and storage.conf. Its container root filesystems still use fuse-overlayfs (the image's binary is needed there); volumes and the share are plain host folders, as for ours. The runner's Podman 5.7 is a reference column only.
- Both jobs set the runner's iptables FORWARD policy to accept. Docker sets it to drop, and netavark 2.x keeps its rules in its own nftables table, so with the drop no nested container had any traffic (run 46932608385).

Networks match Linux. Podman 6.2 blocks traffic between two user networks and from a user network to the default network, and so do all our targets. Only the 5.7 reference forwards it (run 46933029409). The row is no longer an accepted difference.

Latest run 46951803105 (runsc gvisor-windows `isolation` 1f22605bc0, all three Windows modes and the Linux engine) has no gaps. The rows that changed since run 46909388350 (runsc dd6855cd):

| probe | Podman 6.2 on Linux | ours before | ours after | fix |
|---|---|---|---|---|
| sys.keyctl and the `sys.keyctl.*` matrix | EINVAL / Linux's errno per id and op | ENOSYS or ENOKEY where Linux gives EINVAL, ENOTSUP or ok | same as Linux | gvisor-windows `sentry-keyctl-linux-errors`: user and user-session keyrings, KEYCTL_READ, EINVAL for invalid ids, EOPNOTSUPP for unknown ops |
| chown.vol.file, chown.share.file | ok | Linux engine: ok-not-kept | ok | gvisor-windows ADR 0041: a rootless Linux sandbox keeps owners in a hidden host xattr |
| owner.{vol,share}.{ro,zero,dir} (chown of 0444, 0000 files, directories) | ok | Linux engine: ok-not-kept (run 46935296785) | ok | ADR 0041 |
| owner.{vol,share}.create-file, create-dir (as uid 1000) | ok | Linux engine: EINVAL | ok | ADR 0041 |
| owner.{vol,share}.forge.owner (uid 1000 sets the owner xattr to 0:0 on its setuid file) | 1000 | Linux engine: run failed (could not create) | 1000; the xattr is refused (ENOTSUP) and not listed | ADR 0041 |
| xattr.acl-default.vol | ENODATA | ENOTSUP | ENODATA | gofer: reading or removing a POSIX ACL gives ENODATA |
| userns.uidmap, userns.volume-owner | 0:100000:65536, 100000 | run failed (`crun: remount proc: Permission denied`) | same as Linux | gvisor-windows `sentry-mount-setattr`: mount_setattr(2), which crun uses before its remount fallback |
| info.priv.dummy-link (`ip link add type dummy`) | ok | fail | ok | gvisor-windows `sentry-dummy-link` |

What stays different from Linux:
- Linux engine, by design (accepted rows): a symlink a non-root user creates, or any lchown of a symlink, keeps the default owner. A host symlink cannot carry the owner xattr. The same holds for device nodes, and for files only reachable through an O_PATH handle.
- keyctl: no thread or process keyrings, keyrings hold no keys, add_key is ENOSYS.
- mount_setattr: no id-mapped mounts (MOUNT_ATTR_IDMAP gives EINVAL, and Podman falls back), NOSYMFOLLOW cannot be set, NODIRATIME is ignored.
- Info rows that are not gated: `--pid container:` fails with cgroups disabled (also in the 6.2 baseline, which uses the engine's containers.conf). HTTPS from Windows containers fails at times (curl TLS handshake error, rc 35): in run 46951803105 the second try failed on native and rewrite, and the http-to-https fetch on rewrite and rewrite-fxsave, while raw TCP worked everywhere; a separate fix is on gvisor-windows `tls-rewrite-fix`.
