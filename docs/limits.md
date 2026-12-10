# What doesn't work yet

Known limits of the next release (`pin-post070`, state of 2026-12-08), short and factual. Each line names its tree node: `pp:` nodes are in this repo's [roadmap](roadmap.md), `gw:` nodes in [gvisor-windows' roadmap](https://github.com/lhns/gvisor-windows/blob/windows/docs/roadmap.md). "(read from code, unverified)" means nobody ran it. The ranked evidence is in the [parity audit](reviews/2026-12-08-parity-audit.md); [isolation.md](isolation.md) has the probe results. Applies to Windows unless a line says Linux.

## 1. The security boundary on Windows

This is not a security sandbox on Windows. Treat it as a compatibility layer.

- The engine, `runsc.exe`, runs with all your rights and is not confined; a bug in it reaches your files, registry, pipes, processes and network. `gw:platform-sentry-confinement`.
- Every Windows system call stays reachable from a stub process (win32k is off), so a Windows kernel bug is an escape; only a hypervisor backend would be a real boundary. `gw:platform-hypervisor-backend` (parked).
- Under the default lockdown token a stub that gets native code running can still open network sockets (internet, LAN, host loopback services). Stubs as AppContainers close this; they become the default in the next release, and until it ships `WINSTUB_SANDBOX=appcontainer` turns it on. `gw:platform-appcontainer-stubs-default`.
- The gateway's forwarder API (`10.0.2.2:80`, expose and unexpose of host ports) answers only the engine's own network namespace (gvisor-windows ADR 0057; isolation probes `fwd.*`). A `--network host` container shares that namespace and can still open `127.0.0.1` listeners or close published ports, as a host-network container binds host ports on Linux (accepted by the owner, 2026-12-09). Windows and Linux engines. `gw:net-forwarder-api-auth`.
- There is no NT-level isolation between containers: they share one engine and stubs are recycled across them. Linux-level isolation matches Podman (probes). `gw:platform-stub-recycle-per-container`.
- The pages shared between a stub and the engine are not audited as hostile input (read from code, unverified). `gw:sentry-shared-pages-hostile-audit`.

## 2. Podman parity gaps

- The engine reads the proxy variables only from the environment (`HTTP(S)_PROXY`, `NO_PROXY`): no Windows system, WinHTTP or PAC proxy; a proxy on the host's loopback (px, cntlm on `127.0.0.1`) is unreachable and must listen on a LAN address; CIDR entries in `NO_PROXY` are ignored by many tools; edits made inside the running engine to `/etc/containers` are still lost at the next start (use the config folder, [ADR 0022](adr/0022-engine-config-folder-and-proxy.md)). `pp:engine-proxy-ca-registry-config`.
- Published ports (`-p`) are TCP, IPv4 and `127.0.0.1` only. A host IP in `-p` is ignored, `/udp` is refused by the forwarder, and there is no `[::1]` listener (measured, feature sweep: `-p x/udp` makes `podman run` fail with exit 126 "only tcp is forwarded", and `-p 127.0.0.2:8080:80` listens on `127.0.0.1:8080` instead, nothing on 127.0.0.2; stock Podman does both right). Workaround: none for UDP. `gw:net-udp-publish`, `gw:net-publish-host-ip`.
- Containers cannot reach services on the host's localhost; `host.containers.internal` does not map to it. Workaround: listen on the host's LAN address. `pp:launcher-host-loopback-option`.
- One `--share` only; a bind outside it fails, and changing it ends every container. Workaround: share a broad folder. `pp:launcher-multiple-shares`.
- Containers with `--restart=always` or `unless-stopped` are not restarted when the engine starts (after `stop`/`start`, an upgrade or a reboot). Workaround: start them by hand. `pp:engine-restart-policy-on-start`.
- Images of another architecture fail (`--platform linux/arm64`: `Exec format error`; no binfmt_misc, so qemu builds fail too). Node `gw:sentry-foreign-arch-containers`.
- Windows reports a fixed 2 GB `MemTotal` in `/proc/meminfo`, so JVMs without `-Xmx` and auto-tuning databases size themselves from it. Workaround: set the heap or memory explicitly. `gw:sentry-meminfo-windows`.
- There is no engine-wide memory cap and no default per-container limit; a container without `--memory` can take host memory until it runs out. Workaround: always pass `--memory`. `pp:launcher-engine-memory-cap`.
- `podman events` can drop container start events. `pp:engine-events-dropped`.
- Linux engine: `--cpus` undershoots (`--cpus 0.5` gives 0.30 to 0.41 cores). `pp:engine-linux-cpu-cap-undershoot`.
- Fixed: in the forced fxsave mode (`WINSTUB_FPMODE=fxsave`, the CI legs named rewrite-fxsave) on a host CPU with AVX, upper vector register state (ymm, zmm, opmask) was lost on signal return, in forked children and under asynchronous signals, because the Sentry hid XSAVE while the guest's native CPUID showed AVX. Fixed in gvisor-windows bde2dbe7b8 (ADR 0056: the FP state follows XCR0), which ships with the next pin; the vecstate rows of the cpu workload check it. Without the variable no released engine was affected. `gw:platform-fxsave-avx-state-lost`.
- Linux engine: `podman info` says `Rootless: false` although it runs rootless, which can mislead tools that pick a uid strategy from it. `pp:engine-rootless-report`.
- Windows: guests cannot set the access time of files in the image store, volumes or container layers (`touch -a`, `cp -p` and `tar` keep NTFS's own access time), so a Temp cleaner that deletes by last-access age cannot be fooled by an old time from a tar; keep the data folder out of `%TEMP%`. `pp:engine-store-recheck`.
- No systemd: no Quadlet, `podman generate systemd` or `auto-update`; healthchecks run from the engine's own loop. By design. `pp:engine-systemd-decision`.
- No GPU or host devices (`--gpus`, `/dev/dri`), no block devices (unverified for `--gpus`). `pp:engine-gpu-decision`.
- Windows engine: `--device /dev/fuse` fails (`stat /dev/fuse: no such file`); the Linux engine passes it through, and `--device /dev/null:/dev/x` works on both (feature sweep). `pp:engine-win-device-fuse`.
- A container with a failing startup healthcheck (`--health-startup-cmd`) shows `unhealthy` instead of `starting`; `--health-start-period` is right (feature sweep). `pp:engine-startup-healthcheck`.
- `podman container checkpoint` fails: criu is missing on the Windows engine, and the Linux engine says "requires root" like rootless stock Podman. No tree node; rootful Podman with criu was not compared (feature sweep).
- No IPv6 beyond loopback, no ICMP to the internet (`ping 8.8.8.8` fails), no multicast; `--network host` is the engine's network, not the host's. No tree node yet.
- `--userns=auto` fails, and there are no id-mapped mounts (`:idmap`). `pp:engine-userns-auto`.
- Accepted but not enforced: `--blkio-weight`, `--blkio-weight-device`, `--memory-reservation` (a line on the container's stderr) and `--memory-swap` (no swap accounting). Podman refuses the `--device-*-bps`/`iops` limits. SELinux labels and AppArmor options do nothing. Many other flags (`secret`, `kube play`, `checkpoint`, `--network none`, `-P`, `podman top`, ...) have no CI evidence yet. `pp:ci-cli-surface-sweep`.

## 3. Apps that do not run

Windows engine unless a line says otherwise; measured in the `hard` workloads (`docs/workloads-hard-apps.md` on branch `hard-apps`). Their nodes arrive with that branch's merge.

- .NET (ASP.NET sample) crashes at start (exit 139) in all modes. Workaround: native mode with `-e DOTNET_EnableWriteXorExecute=0`; the rewrite modes still crash. `pp:engine-win-jit-double-map`, `pp:engine-win-dotnet-rewrite-segv`.
- RabbitMQ crashes at start. Workaround: `-e RABBITMQ_SERVER_ADDITIONAL_ERL_ARGS="+JMsingle true"`. `pp:engine-win-jit-double-map`.
- `gdb` and `strace` fail because ptrace does not work. `pp:engine-win-ptrace`.
- UPX-packed programs (including the `upx` tool itself) run in native mode once the `upx-tool` fix merges; in the rewrite modes they abort with an unhandled C++ exception (in progress). `gw:platform-upx-rewrite-unwind-abort`, `pp:engine-win-lazy-text-missed-syscall`.
- ClickHouse's server takes 2 to 5 minutes to start (3 s on the Linux engine). Slow, not broken. `pp:engine-win-clickhouse-slow-start`.
- Linux engine: pulling OpenSearch fails (a layer cannot be unpacked, "operation not permitted"); it pulls on Windows. `pp:engine-linux-pull-unpack-eperm`.

Passing in all Windows modes: `apt` upgrading a library it has mapped (liblzma5, in `podman run` and in a build step; a stale temp dir the engine cannot remove no longer blocks the store, ADR 0020), OpenResty, PHP, bun, deno, MongoDB, Kafka, etcd, Prometheus and Grafana, Ruby, Firefox, OpenSearch (Windows). Docker-in-docker and systemd as PID 1 were probed as out of scope.
