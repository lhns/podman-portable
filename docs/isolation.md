# Isolation compared with Podman on Linux

Verdict: containers are isolated from each other and from the engine as with Podman 6.2 on Linux; the probe suite finds no gap on any target (run 46951803105, section below). On Windows the engine is still not a security boundary toward the host, and resource limits are not enforced on either OS. The owner decided on 2026-12-02 that every gap is fixed, not only reported.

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
- Measured by the probe suite (section below): process and IPC visibility between containers, network separation, crun's seccomp profile, capabilities, `--read-only`, `no-new-privileges`, `--privileged`, `--user`, user namespaces, ulimits and setuid now match Podman on Linux on all targets.
- Work: node `ci-isolation-probes`, branch `isolation`.

## Network and storage toward Windows
- Read from gvisor-windows ADR 0014: outbound traffic leaves as the Windows user (internet and LAN); host loopback is off; published ports are `127.0.0.1` and TCP only. The engine's pipe and socket are for the current user only (CI isolation test: a second user cannot reach the engine or its data).
- Read from config: a container sees only the store and the share; the share is writable for every container (modes 0777, ADR 0010).
- Measured by the probe suite: junctions and symlinks out of the share, `..` traversal, hard links across the share, Windows-reserved names and a full store or share behave as on Linux (the container cannot leave the share; a full disk gives ENOSPC and the engine keeps working).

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
