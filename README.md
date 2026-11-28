# podman-portable

Run unmodified [Podman](https://podman.io) on Windows as a standard user: no administrator rights, no Hyper-V, no WSL, no VM. One download, one exe.

Podman runs inside `runsc.exe`, [gVisor for Windows](https://github.com/lhns/gvisor-windows), as a sandboxed Linux engine; you talk to it with the stock Windows `podman` client or the Docker CLI.

**Unofficial.** This project is not affiliated with, endorsed by or sponsored by the Podman project, Red Hat or Google.

**Not a security sandbox on Windows.** The port runs Linux code natively and catches its system calls by rewriting them; code that jumps into the middle of an instruction can still reach the Windows kernel, and host folders are opened with the user's own rights. Treat it as a compatibility layer, not an isolation boundary.

## Requirements

- 64-bit Windows 10 or later (x64). No administrator rights.
- The stock Podman remote client for Windows (`podman-remote-release-windows_amd64.zip` from the [Podman releases](https://github.com/containers/podman/releases); the engine is Podman 6.2.0) and/or the Docker CLI.
- About 1 GB of disk for the unpacked exe and more for images. Internet access to pull images.

## Use

Download `podman-portable.exe` from the [releases](../../releases) and run:

    podman-portable.exe start      # first run unpacks; the engine answers about a minute later
    podman-portable.exe status     # prints the exact connect commands
    podman-portable.exe stop       # graceful: SIGTERM, wait, kill only after 60 s
    podman-portable.exe logs       # -n 100, -f
    podman-portable.exe uninstall  # removes the unpacked files; --purge-data deletes images and containers too

`status` prints the connection for the podman client and for the Docker CLI, for example:

    podman system connection add --default podman-portable-default unix:////./C:/Users/you/AppData/Local/podman-portable/instances/default/sock/podman.sock
    podman version
    podman run --rm alpine echo ok

    $env:DOCKER_HOST = 'npipe:////./pipe/podman-default'
    docker run --rm alpine echo ok

Options of `start`: `--share DIR` (a Windows folder containers may bind-mount from; it appears as `/mnt/<drive>/<path>`), `--storage-driver overlay|vfs` (overlay is the default; a data folder keeps the driver it was made with), `--timeout SECONDS`.

All your containers run in one sandbox, which behaves like Linux Podman: they share networks, pods, volumes and the image store. `podman system connection list` shows it. There is one engine per Windows user; a second `start`, from this exe or any other copy, attaches to the running engine and says so. A newer exe meeting an older running engine reports the version mismatch; `stop` and `start` to upgrade.

The zip asset is the same launcher with `runsc.exe`, `podman.erofs` and `payload.json` beside it instead of inside; it reaches the same engine.

Memory (measured in CI on a runner, per-process counters of the engine's processes): the engine is almost entirely one process, `runsc.exe`, which holds the Sentry's Go heap and the sandbox's memory. Right after `start` it has about 1.4 GB working set (1.38 GB private); after the first container about 1.36 GB; once idle for 30 s the Go runtime gives memory back and it settles at about 0.86 GB working set (0.77 GB private), with a peak of about 1.46 GB while starting and pulling. The helper processes are negligible: the stub processes that run the Linux code take about 3 MB each (the first about 30-47 MB), plus a 7 MB `conhost`. The Sentry's own accounting is not exposed (the guest's `/proc/meminfo` shows a fixed 2 GB placeholder), so the split of runsc.exe between heap and memory file is not measured. Expect about 1 GB while idle and up to 1.5 GB at peak, more with large images or many running containers. The first start takes about 10 s to unpack (exe 173 MB, zip 273 MB); the engine answers about a minute later.

## Where data lives

- `%LOCALAPPDATA%\podman-portable\<version>\`: the unpacked `runsc.exe` and engine image.
- `%LOCALAPPDATA%\podman-portable\instances\default\`: `storage` (images, containers, volumes), `logs`, `sock`, `bundle`, `engine.json`.

Delete the data folder, with the engine stopped, to start from scratch.

## Conditions

The engine is stock Podman 6.2.0 from `quay.io/podman/stable`, pinned by digest (`engine/IMAGE`). It differs from a `podman system service` run as root on Linux in these settings, each a property of the missing Linux host and not a change to Podman:

- storage driver `overlay` on the Sentry's overlay (`vfs` selectable), storage on a Windows folder so images and volumes survive restarts;
- published ports through the windows-nat gateway (a `podman-machine` marker file and `gateway.containers.internal` in the image);
- the engine listens on TCP 8888 inside the sandbox and runsc relays it to the pipe and a unix socket, both for the current user only;
- `containers.conf` and `storage.conf` for a sandbox without systemd or cgroup controllers (cgroupfs manager, cgroups disabled, file events, k8s-file logs, crun);
- the mounts of a container runtime in the spec (proc, sysfs, cgroup2, devpts, tmpfs for `/dev`, `/dev/shm`, `/run`, `/tmp`, `/var/tmp`, device nodes), `/etc/resolv.conf` with the virtual DNS of the NAT, all capabilities;
- runsc flags `--network=windows-nat`, `--overlay2=root:memory`, `--in-sandbox-cgroup=v2`;
- graceful stop with SIGTERM before any kill.

The pass criterion is gvisor-windows' acceptance test (pull, run, TTY, build, bind mounts of Windows folders, published ports, compose, persistence across restarts, isolation between containers) passing as a standard user; CI runs it against the exe built here. Details: the ADR 0002 "Conditions of the pass" in gvisor-windows.

## Relation to gvisor-windows

[lhns/gvisor-windows](https://github.com/lhns/gvisor-windows) is the port of gVisor to Windows (`runsc.exe`) and never refers back to this repository. podman-portable pins one of its commits in `GVISOR_WINDOWS_REF`, builds `runsc.exe` from it in CI and runs its acceptance test from that checkout. Decisions: [docs/adr](docs/adr).

## Build

CI builds everything (`.github/workflows/ci.yml`): `runsc.exe` from the pinned commit, the engine image from the pinned digest (`engine/build-image.sh`, Linux), the payload (`ci/pack.sh`), then `go build` in `cmd/podman-portable`. Releases: run the `release` workflow with a version; it creates a draft.

## License

Apache-2.0 for this repository's code ([LICENSE](LICENSE)). The download bundles gVisor (Apache-2.0), Podman and the packages of the engine image under their own licenses; see [NOTICE](NOTICE).
