# 0008. The engine root holds only what Podman needs

- Status: Accepted (owner decision: "do these recommendations")
- Date: 2026-11-29
- Refines: ADR 0001 (the engine image) and ADR 0002 (the Linux root); the pinned image and Podman's bytes stay as they were.

## Context
The stock image `quay.io/podman/stable` (pinned by digest in `engine/IMAGE`) is 656 MB unpacked, and every version of the launcher unpacks it again. Its composition: qemu user-mode emulators 172 MB, locales 55, Python 51, Podman 48, gcc cc1 44, systemd 27, rpm database 26, Podman's helpers 24, udev hwdb 24, git 13, systemtap 11. Most of it is never used by the engine in the sandbox.

## Decision
`engine/build-image.sh` builds the root from an empty folder and copies in files from the same pinned image (`engine/select-root.py`):
- the files of the RPM hard-requires closure of `podman` (resolved with `rpm` inside the image, not by `ldd`; requirements that only a package scriptlet needs do not count);
- always kept: the file system layout and `/etc/passwd`, `group`, `hosts` and friends, CA certificates (`/etc/pki`, `/etc/ssl`), `/usr/share/containers`, `/etc/containers`, zone data, the C locale, `git`, `bash` and coreutils (the launcher runs `sh -c` and `podman system dial-stdio` in the engine), Podman's helpers (conmon, crun, netavark, aardvark-dns, passt, catatonit for `run --init`) with their closure;
- the qemu emulators for arm64, arm, riscv64, ppc64le and s390x with their binfmt files; the other emulators are dropped;
- left out: Python (nothing in Podman's closure needs it), gcc, systemd beyond its libraries, the rpm database, udev hwdb, systemtap, documentation and translations.

The first CI build prints the size per package and the total (in the job summary). Build guards: `podman --version` and the helpers run in a chroot of the root, and `ld.so --list` over every ELF file must find all its libraries inside the root. The image cache key changes with the script.

## Consequences
- Podman's bytes are the pinned image's; only what surrounds them is gone. Podman still comes from one image, bumped by changing `engine/IMAGE`.
- The root shrinks from 656 MB to about 215 MB, so the exe, the first-run unpack and the folder per version shrink with it.
- A tool a user ran inside the engine itself (not in a container) may be gone; containers bring their own userland and are unaffected.
- gvisor-windows' acceptance harness keeps using the stock image (its ADR 0002 is unchanged).
- Foreign-architecture containers (`--platform linux/arm64`) have their emulators here but still need binfmt_misc in the Sentry; CI prints the result (`ARM64` lines).
- If a Podman update starts needing a file the closure does not list, the guards or the smoke tests fail the build; the fallback is a denylist on the stock root.
