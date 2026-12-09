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

- No proxy, custom CA or registry configuration (no `HTTP(S)_PROXY`, no Windows certificate store, edits under `/etc/containers` are lost at the next start); pulls behind a corporate proxy or TLS inspection most likely fail, with no workaround. `pp:engine-proxy-ca-registry-config`.
- Published ports (`-p`) are TCP, IPv4 and `127.0.0.1` only. A host IP in `-p` is ignored, `/udp` is refused by the forwarder, and there is no `[::1]` listener (read from code, unverified). Workaround: none for UDP. `gw:net-udp-publish`, `gw:net-publish-host-ip`.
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
- No IPv6 beyond loopback, no ICMP to the internet (`ping 8.8.8.8` fails), no multicast; `--network host` is the engine's network, not the host's. No tree node yet.
- `--userns=auto` fails, and there are no id-mapped mounts (`:idmap`). `pp:engine-userns-auto`.
- Accepted but not enforced: `--blkio-weight`, `--blkio-weight-device`, `--memory-reservation` (a line on the container's stderr) and `--memory-swap` (no swap accounting). Podman refuses the `--device-*-bps`/`iops` limits. SELinux labels and AppArmor options do nothing. Many other flags (`secret`, `kube play`, `checkpoint`, `--network none`, `-P`, `podman top`, ...) have no CI evidence yet. `pp:ci-cli-surface-sweep`.

## 3. Apps that do not run

Windows engine unless a line says otherwise; measured in the `hard` workloads (`docs/workloads-hard-apps.md` on branch `hard-apps`). Their nodes arrive with that branch's merge.

- .NET (ASP.NET sample) crashes at start (exit 139) in all modes. Workaround: native mode with `-e DOTNET_EnableWriteXorExecute=0`; the rewrite modes still crash. `pp:engine-win-jit-double-map`, `pp:engine-win-dotnet-rewrite-segv`.
- RabbitMQ crashes at start. Workaround: `-e RABBITMQ_SERVER_ADDITIONAL_ERL_ARGS="+JMsingle true"`. `pp:engine-win-jit-double-map`.
- `gdb` and `strace` fail because ptrace does not work. `pp:engine-win-ptrace`.
- UPX-packed programs (including the `upx` tool itself) run in native mode once the `upx-tool` fix merges; in the rewrite modes they abort with an unhandled C++ exception (in progress). `gw:platform-upx-rewrite-unwind-abort`, `pp:engine-win-lazy-text-missed-syscall`.
- `apt` or `dpkg` replacing a library it has mapped during `podman build` (for example `apt-get install xz-utils` upgrading liblzma5) panics the engine and can leave the store stale, so every later call fails until the store is repaired. Workaround: avoid upgrading in-use libraries in a build step. `pp:engine-dpkg-inuse-lib`, `pp:engine-win-store-stale-tempdir`.
- ClickHouse's server takes 2 to 5 minutes to start (3 s on the Linux engine). Slow, not broken. `pp:engine-win-clickhouse-slow-start`.
- Linux engine: pulling OpenSearch fails (a layer cannot be unpacked, "operation not permitted"); it pulls on Windows. `pp:engine-linux-pull-unpack-eperm`.

Passing in all Windows modes: OpenResty, PHP, bun, deno, MongoDB, Kafka, etcd, Prometheus and Grafana, Ruby, Firefox, OpenSearch (Windows). Docker-in-docker and systemd as PID 1 were probed as out of scope.
