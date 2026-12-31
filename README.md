# podman-portable

Run unmodified [Podman](https://podman.io) as a standard user: on Windows without administrator rights, Hyper-V, WSL or a VM, on Linux without root or a daemon. One download, one executable.

Podman runs inside `runsc`, [gVisor](https://github.com/lhns/gvisor-windows) (`runsc.exe` on Windows, a rootless `runsc` on Linux), as a sandboxed Linux engine; you talk to it with the stock `podman` client or the Docker CLI. [Linux](#linux) has its own section; the rest of this page describes Windows.

**Unofficial.** This project is not affiliated with, endorsed by or sponsored by the Podman project, Red Hat or Google.

**Not a security sandbox on Windows.** The port runs Linux code natively and catches its system calls by rewriting them; code that jumps into the middle of an instruction can still reach the Windows kernel (the stub processes run as AppContainers, so they cannot open sockets or read the registry, but every NT system call stays reachable), and the engine and host folders use the user's own rights. Treat it as a compatibility layer, not an isolation boundary. Known limits and apps that do not run yet: [docs/limits.md](docs/limits.md). In short: published ports are TCP on `127.0.0.1` only (no UDP, no host IP), containers cannot reach the host's localhost, one `--share`, restart policies do not apply when the engine starts, `/proc/meminfo` shows a fixed 2 GB on Windows, there is no systemd (no Quadlet, `generate systemd`, `auto-update`), no GPU, and .NET, RabbitMQ, `strace` and `gdb` do not run on Windows (workarounds there).

## Requirements

- 64-bit Windows 10 or later (x64). No administrator rights.
- Nothing else: the download carries the stock Podman 6.2.0 remote client, and the compose provider (see [One file, clients included](#one-file-clients-included)). You can use your own clients instead.
- About 400 MB of disk for the unpacked exe (one folder per version; `upgrade` and the next start remove older versions) and more for images. Internet access to pull images.

## Use

Download `podman-portable-windows-amd64.exe` from the [releases](../../releases) (rename it to `podman-portable.exe`; that is the name used below) and run:

    podman-portable.exe start      # the first start of a version unpacks it once (a few seconds); the engine answers seconds later
    podman-portable.exe status     # prints the exact connect commands
    podman-portable.exe stop       # graceful: SIGTERM, wait, kill only after 60 s
    podman-portable.exe logs       # -n 100, -f
    podman-portable.exe upgrade    # a newer exe replaces the older running engine, keeping your data
    podman-portable.exe uninstall  # removes the unpacked files; --purge-data deletes images and containers too

`status` prints the connection for the podman client and for your own Docker tools (the engine speaks the Docker API), for example:

    podman system connection add --default podman-portable-default unix:////./C:/Users/you/AppData/Local/podman-portable/instances/default/sock/podman.sock
    podman version
    podman run --rm alpine echo ok

    $env:DOCKER_HOST = 'npipe:////./pipe/podman-<user>-default'
    docker run --rm alpine echo ok

Databases and other write + sync heavy data belong on volumes (`-v name:/path`), which live in the engine's store, not on the share.

Options of `start`: `--share DIR` (a Windows folder containers may bind-mount from; it appears as `/mnt/<drive>/<path>`, and `C:\...` paths from `docker compose` reach it too; what Windows made there is rwx for every container user, as with Docker Desktop; a bind of a folder outside it fails, and the `podman` or `docker` call that failed says which folder is outside the share; a `podman` or `docker` call that starts the engine uses the share of the last `start`), `--share-handles short|parked` (short, the default: the engine closes a share file's host handle after each call, so Windows editors can save files containers read; parked keeps it open about 1 s after repeated use, which speeds up write + sync loops on the share but makes a Windows safe save of such a file fail meanwhile; ADR 0014), `--disk-reserve MIB` (256 by default, 0 turns it off: containers get "no space left" while that much of the disk is still free, which only the engine may use, so it keeps answering and recording exit codes on a full disk; gvisor-windows ADR 0044), `--text-cache-mb MB` (fixes the size of the engine's cache of patched code; by default it starts at 384 MB and grows for large programs such as ClickHouse, up to 1 GiB or a tenth of the memory, and shrinks back when idle; gvisor-windows ADR 0066; the patched code is also kept on disk in `%LOCALAPPDATA%\podman-portable\patchcache`, up to 1 GiB, so a later engine start (after a reboot: expected, untested) takes much of it from disk (the engine starts about 1 s faster; how much an app gains varies, see docs/limits.md; a new engine build or Windows build empties the folder); `uninstall` deletes that folder, and an empty `WINSTUB_TEXTCACHE_DIR` variable turns it off; gvisor-windows ADR 0067), `--storage-driver overlay|vfs` (overlay is the default; a data folder keeps the driver it was made with), `--timeout SECONDS`.

All your containers run in one sandbox, which behaves like Linux Podman: they share networks, pods, volumes and the image store. `podman system connection list` shows it. There is one engine per Windows user; a second `start`, from this exe or any other copy, attaches to the running engine and says so. A newer exe meeting an older running engine upgrades it when no container runs (see [Upgrading](#upgrading)).

The zip asset is the same launcher with `runsc.exe`, `podman.erofs` and `payload.json` beside it instead of inside; it reaches the same engine.

Memory (measured in CI on a runner, per-process counters of the engine's processes): the engine is almost entirely one process, `runsc.exe`, which holds the Sentry's Go heap and the sandbox's memory. Right after `start` its working set is about 0.15 GB (0.13 GB private; the peak while starting is about 0.75 GB); after the first container about 0.5 GB; once idle for 30 s about 0.46 GB. All the engine's processes together: about 0.2 GB right after `start`, 0.58 GB after the first container, 0.54 GB idle. The helper processes are small: the stub processes that run the Linux code take about 3 MB each (the first about 30-50 MB), plus a 7 MB `conhost`. The Sentry's own accounting is not exposed (the guest's `/proc/meminfo` shows a fixed 2 GB placeholder). Expect about 0.5 GB while idle, more with large images or many running containers. The exe is 127 MB, the zip 164 MB; the first start of a version unpacks about 390 MB in about 5 s, and the engine answers about 4 s later (CI runner). A first image pull can take a while on a cold store (a cold `debian` pull took 17 s in CI); interrupting it and retrying makes it slower, because the abandoned unpack keeps running.

## Upgrading

Download the new exe and run `podman-portable upgrade` with it. It stops the engine of the older version with that version's own files, starts the new version with the same share and storage driver, waits until it answers, replaces the copies made by `install` and removes the old version's folder. Your images, containers and volumes stay. If the new engine does not come up, the old one is started again and the command says so. Running containers end with the engine; when the new engine starts, containers with `--restart always`, and `unless-stopped` ones you did not stop, are started again (what `podman-restart.service` does on Linux).

`start` from a newer exe does the same when no container runs; if containers run, it refuses, lists them and names `upgrade`. `podman` and `docker` calls never restart the engine; when it is older than the exe they print one line (only on a terminal) that `podman-portable upgrade` upgrades it. Development builds (`dev-...`) never upgrade on `start`; `upgrade` always works. There is no self-download: you download the release yourself ([ADR 0009](docs/adr/0009-upgrades.md)).

A start also runs Podman's store check on the first start of a store and again when image-layer folders changed from outside since the last check (v0.5 and v0.6 left half-removed layers; a Windows Temp cleaner can delete image files while the engine is stopped). It removes the images that lost files, one line each (pull them again); a clean store prints nothing. Keep the data folder out of `%TEMP%`: a start warns when it is inside ([ADR 0019](docs/adr/0019-store-recheck-after-outside-changes.md)).

## Where data lives

- `%LOCALAPPDATA%\podman-portable\<version>\`: the unpacked `runsc.exe` and engine image.
- `%LOCALAPPDATA%\podman-portable\instances\default\`: `storage` (images, containers, volumes), `logs`, `sock`, `bundle`, `engine.json`.

Delete the data folder, with the engine stopped, to start from scratch.

## One file, clients included

The download also carries the stock clients, unmodified and pinned by SHA-256 (`clients/CLIENTS`; origins and licenses in [NOTICE](NOTICE)): the Podman 6.2.0 remote client and docker compose 2.29.7, which `podman compose` uses as its provider. There is no Docker CLI: `docker` is Podman's docker-compatible name, as with the `podman-docker` package. The compose provider is the pinned docker compose 2.29.7, so compose-file features newer than that may be missing (not tested). `podman machine` commands do not apply: there is no VM, the engine is started by `podman-portable start` (the image only carries a `podman-machine` marker for port forwarding and path translation, [ADR 0010](docs/adr/0010-engine-translates-windows-bind-paths.md)).

    podman-portable podman ps -a              # the embedded podman client, connected to your engine
    podman-portable docker ps                 # the same client under its docker name: `docker ...` is `podman ...`
    podman-portable docker compose up         # = podman compose up, with the embedded docker-compose as provider

The engine starts by itself on the first client call (one line on stderr, nothing on stdout, so `--format json` pipes cleanly). The connection and the compose provider are passed in the environment of that one call (`CONTAINER_HOST`, `DOCKER_HOST` for the provider, `PODMAN_COMPOSE_PROVIDER`); your own `~/.docker` and podman connections are not touched. `status` still prints `DOCKER_HOST` for your own Docker tools (the engine speaks the Docker API too). Arguments, stdin, TTY (`-it`), Ctrl-C and exit codes pass through to the client unchanged. There is deliberately no shortcut without the `podman` or `docker` word: `start`, `stop` and `logs` are the launcher's.

Image names without a registry (`postgres`, `redis:7`) resolve to `docker.io`, as with Docker, and never prompt ([ADR 0005](docs/adr/0005-short-names-resolve-to-docker-io.md)).

The same file acts as the client when it is started under the name `podman`, `docker` (`.exe` on Windows). `podman-portable install` is the opt-in that does this for you: it puts `podman-portable`, `podman` and `docker` in `%LOCALAPPDATA%\podman-portable\bin` (Windows, and in front of your user PATH) or `~/.local/bin` (Linux), tells you which `podman` or `docker` already on your PATH they come before, and refuses to replace files it did not make (`--force` overrides). `uninstall` removes them again.

## Linux

One binary, `podman-portable-linux-amd64` (x86-64) from the [releases](../../releases); rename it to `podman-portable` (the commands below use that name). The release's file names carry no version: it is the tag and the output of `podman-portable --version`. The engine is the same Podman 6.2.0 in a rootless gVisor sandbox: no root, no daemon, no docker group.

Requirements:

- Linux x86-64 with unprivileged user namespaces. Ubuntu 23.10 and later (24.04 included) block them through AppArmor; allow them once, as root (`start` checks this, names the setting and changes nothing):

      sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0
      echo kernel.apparmor_restrict_unprivileged_userns=0 | sudo tee /etc/sysctl.d/60-userns.conf   # keep it after a reboot

  Other kernels may need `kernel.unprivileged_userns_clone=1` (Debian) or `user.max_user_namespaces` above 0.
- Nothing else: the binary carries the stock podman remote client and the compose provider. It needs neither `socat` nor `uidmap`.
- About 400 MB of disk for the unpacked files (one folder per version; `upgrade` and the next start remove older versions), more for images; internet access to pull images.

Use:

    chmod +x podman-portable
    ./podman-portable start      # the first start of a version unpacks it once (about a second); the engine answers seconds later
    ./podman-portable status     # prints the connect commands
    ./podman-portable stop       # graceful: SIGTERM to Podman, wait, kill only after 60 s
    ./podman-portable logs       # -n 100, -f
    ./podman-portable uninstall  # removes the unpacked files; --purge-data deletes images and containers too

`status` prints, for example:

    podman system connection add --default podman-portable-default unix:///run/user/1000/podman-portable/podman.sock
    DOCKER_HOST=unix:///run/user/1000/podman-portable/podman.sock

Options of `start`: `--share DIR` (a folder containers may bind-mount from; it is visible in the engine at the same path), `--storage-driver overlay|vfs`, `--disk-reserve MIB` (free space the engine keeps, default 256, 0 = off), `--timeout SECONDS`. As on Windows there is one engine per user, enforced by a lock file in the data folder; a second `start` attaches and says so.

Where things are: `$XDG_DATA_HOME/podman-portable` (default `~/.local/share/podman-portable`): `<version>/` is the unpacked runsc, its sidecars and the engine root (`rootfs/`); `instances/default/` holds `storage` (images, containers, volumes), `logs`, `engine.json` and the lock files. The socket is in `$XDG_RUNTIME_DIR/podman-portable/` (mode 0600 in a 0700 folder), or in `instances/default/sock/` without `XDG_RUNTIME_DIR`. The Android instance (`podman-portable android start|stop|status|logs|reset`: Android in its own engine with its own `instances/android/` data folder, adb on `127.0.0.1:5555`; Android's data is the volume `android-data` in that instance, and `android reset` deletes it) has its socket in `$XDG_RUNTIME_DIR/podman-portable/android/` (or `instances/android/sock/`).

Tested distributions (CI: start, a container, compose as an unprivileged user; the Ubuntu rows also run the 10-step acceptance):

| Distro | Kernel | Root step needed | Result |
|---|---|---|---|
| Ubuntu 22.04 (runner image) | 6.8 azure | `sysctl kernel.apparmor_restrict_unprivileged_userns=0` (CI sets it; harmless where it does not exist) | pass |
| Ubuntu 24.04 (runner image) | 7.0 azure | the same sysctl | pass |
| Ubuntu 26.04 (`ubuntu-latest`) | 7.0 azure | the same sysctl | pass |
| Fedora 45 Cloud (SELinux enforcing, QEMU VM on a runner without KVM) | 7.2 | none | pass: start, container, compose with service-name DNS; no AVC denials |

Kernel versions are those of the CI images and move with them.

Things to know:

- Networking is gVisor's user-space NAT, as on Windows: the default bridge network, `-p` and service names in compose work; throughput is not that of a kernel network stack. The engine's API is on no host port: Podman listens on a unix socket inside the sandbox, and the launcher relays each connection of your socket (mode 0600, in a folder only you can enter) into it with `runsc exec`, so other users of the machine cannot reach it. Ports you publish with `-p` are opened on `127.0.0.1` as usual.
- DNS uses the host's nameserver; for the systemd-resolved stub (`127.0.0.53`) the upstream servers from `/run/systemd/resolve/resolv.conf`.
- Memory: the sandbox's root file system overlay is in memory, and the engine is one Sentry process. See the numbers CI prints in the summary of the `linux` job (`MEMORY` lines: right after start and after the first container); CI measured about 0.35 GB over all the engine's processes right after start and 0.5 GB after the first container (the binary is 145 MB; the first start unpacks 394 MB in about 1 s); plan for more with large images or many containers. A first image pull can take a while, and interrupting and retrying it makes it slower.
- Code a program writes into memory that is writable and executable at once runs unpatched; raw system calls in such code are not supported (gvisor-windows ADR 0030). Java, Node, .NET and Python are not affected here (on Windows .NET has its own start crash, see [docs/limits.md](docs/limits.md)).
- The sandbox is gVisor, not a VM: it is a stronger boundary than plain rootless containers, but containers still share your user's rights on host folders you share.

## Behind a proxy, custom registries and CAs

The engine reads its settings at every start (`podman-portable stop`, then `start`, applies a change).

**Proxy.** `start` reads `HTTP_PROXY`, `HTTPS_PROXY`, `FTP_PROXY` and `NO_PROXY` (upper or lower case; upper wins) from its own environment and gives them to the engine, in both cases. `NO_PROXY` gets the engine-internal names appended (`localhost`, `127.0.0.1`, `::1`, `10.0.2.2`, `10.0.2.15`, `host.containers.internal`, `gateway.containers.internal`); with no proxy variable nothing is added. Set the variables in your user environment, not only in one shell, so an auto-start (the first `podman` or `docker` call) gets them too. Pulls, pushes and `podman build` use the proxy, and containers created by the podman client get the variables through Podman's `http_proxy` default (`--http-proxy=false` turns it off). Docker clients pass the proxies of their own `~/.docker/config.json`, as with Docker. The proxy's credentials end up in `bundle/config.json` of the data folder and in the containers' environment (`inspect`), as on Linux Podman.

The engine cannot reach this computer's loopback: a proxy on `127.0.0.1` or `localhost` (px, cntlm) must also listen on a LAN address (or `0.0.0.0`), and the variable must name that address. `start` prints a warning when a variable points at loopback and changes nothing. The Windows system proxy settings and PAC files are not read.

**Config folder.** `<data folder>/config/` (`%LOCALAPPDATA%\podman-portable\instances\default\config` on Windows, `~/.local/share/podman-portable/instances/default/config` on Linux; `status` prints it) is created at every start with the empty subfolders `containers` and `ca`, and is mounted read-only into the engine:

- `containers/` is copied over the engine's `/etc/containers`: a file at the same relative path replaces the image's, new files are added, nothing is deleted. For example a mirror in `containers/registries.conf.d/60-mirror.conf`:

      [[registry]]
      prefix = "docker.io"
      location = "docker.io"
      [[registry.mirror]]
      location = "mirror.corp.example/dockerhub"

- `containers/certs.d/<host>_<port>/ca.crt` is the CA of a registry (`certs.d/registry.corp.example_5443/ca.crt`). Windows folders cannot hold a `:`, so `_` stands for it; the engine renames the folder to `<host>:<port>`. `<host>:<port>` itself also works on Linux.
- `containers/policy.json` replaces the image's signature policy; `containers/containers.conf.d/*.conf` are containers.conf drop-ins. Name a drop-in so that it sorts after `99-podman-portable.conf` (for example `99-zz-mine.conf`) to override the engine's own settings. A file that replaces `storage.conf` or `99-podman-portable.conf` can break the engine, as editing `/etc/containers` on Linux can.
- `ca/*.crt` and `ca/*.pem` are added to the engine's trusted roots, for a TLS-inspecting proxy or an internal registry.

**Host CAs.** At every start the launcher exports the CAs your computer trusts (Windows: the current user's Trusted Root store, which includes the machine's; Linux: the system bundle) to `bundle/ca/host.pem` and the engine adds them to its roots, so a proxy CA that IT installed works without a copy. The engine's own roots stay; the sets are merged. If the export fails, `start` warns and goes on.

Edits made inside the running engine to `/etc/containers` are lost at the next start; use the config folder ([ADR 0022](docs/adr/0022-engine-config-folder-and-proxy.md)).

## Conditions

The engine is Podman 6.2.0 from `quay.io/podman/stable`, pinned by digest (`engine/IMAGE`); the root keeps only the files Podman needs from that image, about 215 MB instead of 656 MB ([ADR 0008](docs/adr/0008-minimal-engine-root.md)). The `podman` binary is built again from the same source with three small patches: the state database in WAL mode with `synchronous=NORMAL`, which saves the 33 disk flushes of each `podman run` ([ADR 0018](docs/adr/0018-podman-sqlite-wal.md)); a stale temp dir that cannot be removed no longer fails the store ([ADR 0020](docs/adr/0020-stale-temp-dirs-never-fail-the-store.md)); and, on the Linux engine, device nodes in an image layer are skipped where the store refuses them ([ADR 0021](docs/adr/0021-device-nodes-skipped-where-the-store-refuses-them.md)). It differs from a `podman system service` run as root on Linux in these settings, each a property of the missing Linux host and not a change to Podman:

- storage driver `overlay` on the Sentry's overlay (`vfs` selectable), storage on a Windows folder so images and volumes survive restarts;
- published ports through the windows-nat gateway, and Windows bind paths from `docker compose` translated by the API server (a `podman-machine` marker file of type `hyperv` and `gateway.containers.internal` in the image, [ADR 0010](docs/adr/0010-engine-translates-windows-bind-paths.md));
- Podman listens only on `/run/podman/podman.sock` inside the sandbox (linked as `/var/run/docker.sock`); runsc relays the pipe and a unix socket on the host to it, both for the current user only, and no TCP listener is reachable from containers ([ADR 0013](docs/adr/0013-engine-api-on-a-unix-socket-only.md), [docs/isolation.md](docs/isolation.md)). Containers that mount the Docker socket (Testcontainers' Ryuk, docker-in-docker clients) work ([ADR 0012](docs/adr/0012-docker-socket-in-engine.md)); mounting it gives that container control of the engine, as with Docker;
- `containers.conf` and `storage.conf` for a sandbox without systemd (cgroupfs manager on the Sentry's cgroup2 tree, file events, k8s-file logs, crun);
- the mounts of a container runtime in the spec (proc, sysfs, cgroup2, devpts, tmpfs for `/dev`, `/dev/shm`, `/run`, `/tmp`, `/var/tmp`, device nodes), `/etc/resolv.conf` with the virtual DNS of the NAT, all capabilities;
- runsc flags `--network=windows-nat`, `--overlay2=root:memory`, `--in-sandbox-cgroup=v2`;
- graceful stop with SIGTERM before any kill.
- healthchecks are run by the engine's own scheduler (`podman-healthcheck-loop`), since Podman schedules them with systemd timers ([ADR 0011](docs/adr/0011-healthchecks-without-systemd.md)); compose's `depends_on: condition: service_healthy` and `up --wait` work;
- `containers.conf` is also installed as the last drop-in, because the image's vendor drop-in sets the journald log driver and there is no journal.

Resource limits are enforced by the Sentry's cgroup2 controllers (gvisor-windows ADR 0038; measured on Windows and Linux): `--memory` (over the limit a container is OOM-killed, exit 137, OOMKilled true), `--pids-limit`, and `--cpus`/`--cpu-quota` and `--cpuset-cpus` (Windows jobs over the container's processes; the engine's own work for a container's system calls is outside the cap; on Linux a capped container gets 60 to 80 % of its cap). `podman stats` shows memory. `--cpu-shares` is enforced on Windows as a job weight (400 against 800 splits CPU time 0.44 to 0.58; on Linux the Sentry's tick throttle applies, not measured), and block I/O limits and `--memory-reservation` are accepted and not enforced. A container without `--memory` can use host memory until the host runs out; on Windows the engine's file cache is bounded (`RUNSC_FILE_CACHE_MAX`, default a quarter of physical memory) and returned when the engine is idle; on Linux the file cache is the host kernel's.

Engine settings from the environment: runsc.exe gets the environment of the call that starts the engine (`start`, or the first client call), so gvisor-windows' variables (`WINSTUB_*`, `RUNSC_*`) apply to it; they are read at the engine's start, so `podman-portable stop` first if it runs. For example `WINSTUB_SANDBOX=lockdown` runs the stub processes under the previous restricted token instead of the default AppContainers (gvisor-windows ADR 0054, ADR 0050; the lockdown token is ADR 0040; under it a stub can open sockets); the engine's log (`instances\default\logs\engine-*.err`) names the variant it ran (`winstub: sandbox appcontainer`). CI runs the Windows jobs with a variant through the `sandbox` input of `ci`, `isolation-probes`, `workloads` and `workloads-agent-workspace` (`ci/sandbox-variant.ps1`).

The pass criterion is gvisor-windows' acceptance test (pull, run, TTY, build, bind mounts of Windows folders, published ports, compose, persistence across restarts, isolation between containers) passing as a standard user; CI runs it against the exe built here. Details: the ADR 0002 "Conditions of the pass" in gvisor-windows.

## What CI checks for apps

On top of the acceptance test, CI runs real programs through the exe in every Windows mode and on Linux, and fails when one breaks (`ci/app-check.ps1`, `ci/app-check.sh`; it prints a timing line per step):

- Java: `eclipse-temurin:21-jdk` runs `java -version`, `javac`, an 8-thread program, 30 s of GC pressure and `jshell` (`tests/apps`).
- postgres 16 on a volume with a published port: `pgbench` read-write and select-only, then `podman restart`, the data still there (500000 rows) and the port still answering from the host. The port check is a real `SELECT 1` in the PostgreSQL wire protocol (trust auth, answer within 10 s). Then the engine is stopped and started, the container started again, and the written row, the 500000 rows and the `SELECT 1` must survive that restart too (on Linux this part runs once postgres starts there).
- nginx with a published port: HTTP 200 from the host, again after `podman restart`.

## Relation to gvisor-windows

[lhns/gvisor-windows](https://github.com/lhns/gvisor-windows) is the port of gVisor to Windows (`runsc.exe`) and never refers back to this repository. podman-portable pins one of its commits in `GVISOR_WINDOWS_REF`, builds `runsc.exe` (and the Linux `runsc`) from it in CI and runs its acceptance test from that checkout. Decisions: [docs/adr](docs/adr).

## Build

CI builds everything (`.github/workflows/ci.yml`): `runsc.exe` from the pinned commit, the engine image from the pinned digest (`engine/build-image.sh`, Linux), the payload (`ci/pack.sh`), then `go build` in `cmd/podman-portable`. The Linux build is the `*-linux` jobs (the stock clients are fetched and hash-checked by `ci/fetch-clients.sh` for both platforms): `runsc` and `gvisor_sentry` from the same commit, sidecars from the official release in `GVISOR_SIDECARS_RELEASE`, the engine root as `rootfs.tar` (`ci/pack-linux.sh`), then `go build` for `linux/amd64`; the `linux` job runs `ci/linux-test.sh` as a fresh unprivileged user. Releases: run the `release` workflow with a version; it publishes a pre-release directly ([ADR 0002](docs/adr/0002-linux-launcher-and-direct-prereleases.md)).

## License

Apache-2.0 for this repository's code ([LICENSE](LICENSE)). The download bundles gVisor (Apache-2.0), Podman and the packages of the engine image under their own licenses; see [NOTICE](NOTICE).
