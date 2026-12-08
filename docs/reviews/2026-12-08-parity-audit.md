> Snapshot of 2026-12-08. The follow-ups are tracked as nodes in the [roadmap](../roadmap.md); this file is not updated.

# podman-portable: parity and isolation gaps against Podman on Linux

Audit of 2026-12-08, read-only. Scope: v0.7.0 (main) and the next-release candidate `pin-post070` (gvisor-windows f9723f2bc4; `windows` head 6a53c75433). Ratings were reviewed with the advisor (Fable).

Evidence used:
- podman-portable `pin-post070`: ci 47810667627, isolation-probes 47810672992, workloads 47810680525, workloads-agent-workspace 47935285309. All green.
- gvisor-windows `windows` gates 47937788838 to 47937833525: all green. windows-profile 47937840318 was still running.
- Docs, ADRs and code as cited in each row.

No end-to-end podman-portable evidence exists yet for AppContainer stubs. The `ac-evidence` runs (47899936794 to 47899976872) are queued or ended in startup_failure.

**What the isolation probes do and do not prove.** The baseline is rootful Podman 6.2, run nested and with the engine's own `containers.conf`. "No gated gap" therefore means "same as Podman configured like ours". It does not mean "same as a stock Linux install".

The rows below are rated from the config, not from the probe table, where the config is the cause:
- `keyring = false`;
- `events_logger = file`;
- `k8s-file` logs;
- no systemd;
- `--userns=auto`, which fails on both sides.

The probes measure Linux-ABI isolation only. The NT-level layer on Windows is covered by gvisor-windows results 3m and 3z.

Legend:
- **Applies:** W = Windows engine, L = Linux engine.
- **Severity:** blocks = blocks common use; surprise = surprises users; edge = edge case; cosm = cosmetic.
- **Security:** none, low, med or high.
- **Evidence:** a run id means measured; "doc" means a doc or ADR line; "code" means read from source but not run; "unverified" means nothing was found.
- **Effort:** S, M or L.
- **Node:** an existing tree node id (pp: = podman-portable, gw: = gvisor-windows), or **missing**.

## Ranked table

Ranking rule: security impact first (high, then med), then severity (blocks, surprise, edge, cosm), then reach (W+L before W or L). Comparisons are against Podman 6.2 on Linux unless a row names Docker or Docker Desktop.

| # | Gap | Applies | Severity | Security | Evidence | Effort | Node |
|---|---|---|---|---|---|---|---|
| 1 | The engine runs `runsc.exe` with the user's full rights. A Sentry bug, or an escape into it, reaches all of the user's files, registry, pipes, processes and network. | W | surprise (README: "Not a security sandbox") | **high** | doc: results 3m, ADR 0040 Consequences | L | gw:platform-sentry-confinement (next) |
| 2 | Every NT system call stays reachable from a stub (win32k is off). A Windows kernel bug is an escape. The only real boundary would be a hypervisor platform. | W | edge | **high** | doc: results 3m "kernel attack surface" | L | gw:platform-hypervisor-backend (parked) |
| 3 | (v0.7.0: lockdown only; the AppContainer opt-in exists only on `pin-post070`, merged after the release per 3zb) A stub that runs NT code (by jumping into mid-instruction code, through a raw syscall in W+X memory, or by calling ntdll via `gs:[0x60]`) can still open sockets by default. It reaches the internet, the LAN and **host loopback services** as the user, bypassing the NAT and its "host loopback off" policy. AppContainer closes this but is opt-in. | W | edge | **med-high** | measured: TestStubEscape (3m runs 46869328312, 46901820973); 3z runs 47232598189, 47240957129 | S (flip the default) | gw:platform-appcontainer-stubs-default (owner decision) |
| 4 | Any container can call the gateway's unauthenticated forwarder API at `10.0.2.2:80` (`/services/forwarder/expose` and `/unexpose`). It can open `127.0.0.1:<any free port>` listeners on the host that relay into the engine's network namespace, and it can close other containers' published ports. That allows port squatting, catching localhost clients of a service that is not running yet, and denial of service. Source-IP filtering is not enough, because netavark masquerades container traffic to 10.0.2.15. | W+L (the Linux engine uses `--network=windows-nat` too) | edge | **med** | code only, unprobed: winnat `tcp.go:34`, `runsc/boot/network_winnat.go:83-140`. The probe `c/api.sh` tries only port 8888 (bridge containers did reach 10.0.2.2 there: `api.default.10.0.2.2`), so whether a bridge container reaches `:80` is also unmeasured | M | **missing** |
| 5 | Containers have no NT-level isolation from each other. All of a user's containers share one Sentry, and stubs are recycled across processes (ADR 0022). A container that has NT code execution (row 3) can leave threads or patches in a stub that a process of another container then gets. Podman on Linux separates containers by the kernel. Stubs that ever joined a CPU job are not recycled. | W | edge | **med** | doc: 3m "Recycled stubs", ADR 0040 ("one trust domain"; in podman-portable that is all of a user's containers) | S-M (recycle only within a cgroup) | **missing** |
| 6 | The shared pages are not audited as hostile input. A guest can write its own thread pages and control area at any time, and the Sentry reads registers and requests from them. | W | edge | **med** | doc: 3m "The shared pages", ADR 0040 | M | **missing** |
| 7 | There is no proxy, custom CA or registry config. The engine's environment is fixed: no `HTTP(S)_PROXY`/`NO_PROXY`, and no Windows certificate store or WinHTTP proxy. Pulls dial out directly with `net.Dial`. `/etc/containers` (registries.conf mirrors and insecure registries, `certs.d`, `policy.json`) lives on the read-only erofs root under a memory overlay, so any edit is lost at the next engine start. Behind a corporate proxy or a TLS-inspecting gateway, pulls most likely fail with no workaround. | W+L | **blocks** (in enterprise networks) | low | code: `spec_windows.go` process env, `engine/build-image.sh`; no runtime test | M | **missing** |
| 8 | Security software can block the stub. Defender flagged it on the dev VM (Behavior:Win32/DefenseEvasion.A!ml), and no engine started there. CI runners have real-time protection off, so CI cannot see this. 3zb's dev-VM row says "Defender detections: none" on 2026-12-05, while the node is still in-progress (exclusion or withdrawn detection?). No test exists on a managed work machine with EDR. | W | **blocks** where it triggers | none | doc: gw node notes, results 2u; conflicting row in 3zb | M | gw:platform-stub-blocked-by-defender (in-progress), gw:ops-run-on-a-work-machine |
| 9 | Ports can only be published as TCP on `127.0.0.1`, IPv4 only. `-p x/udp` gets HTTP 400 "only tcp is forwarded" from the forwarder; whether Podman then fails the start or just doesn't publish is unverified. A host IP in `-p` (`0.0.0.0:`, a LAN address) is ignored, so the LAN cannot reach published ports, and no `[::1]` listener exists. Podman on Linux binds `0.0.0.0` by default; Docker Desktop binds all interfaces. Windows clients that try `localhost` → `::1` first may fail or be slow (unverified). | W+L | surprise (UDP services: blocks) | none (loopback-only is safer) | code: `forwarderAPI` protocol check, `winnat.Publish` `tcp4` 127.0.0.1; doc: ADR 0014, README Linux "Things to know" | M (UDP), S-M (opt-in host IP) | **missing** |
| 10 | Containers cannot reach services on the host's localhost. HostLoopback is off and the launcher exposes no option for it. Podman on Linux reaches them through `host.containers.internal` (pasta/slirp map it to the host); Docker Desktop users rely on `host.docker.internal`. The workaround is to listen on the host's LAN address. | W+L | surprise | none (safer) | doc: ADR 0014, ADR 0018, isolation.md; acceptance probes | S (opt-in `start --host-loopback`) | **missing** |
| 11 | Only one bind root is allowed: a single `--share`. A bind outside it fails (with a clear message). Changing the share means `stop`/`start`, which ends every container. Podman on Linux binds any path the user can read. On Windows, folders that existed before keep NTFS case-insensitivity inside containers. | W+L | surprise (workaround: share a broad folder) | none | measured: acceptance `bind-outside-share` (47810667627); doc: gw ADR 0018, results 2-windows-directfs (case sensitivity) | M | pp:engine-bind-outside-share (done, message only); multiple shares **missing** |
| 12 | Containers are not restarted after the engine restarts. `--restart=always` and `unless-stopped` containers stay down after `stop`/`start`, an upgrade or a reboot. Docker starts them with the daemon. Podman on Linux needs `podman-restart.service` enabled (the default for rootful installs from packages; rootless users must enable it), so Linux parity is "available but opt-in". The engine also does not start at logon. Restart policies within one engine's life are untested. | W+L | surprise | none | doc: README "Upgrading" (l.49); code: the engine command runs only `system service` (spec_windows.go/spec_linux.go:55); no `--restart` in CI | S (`podman start --all --filter restart-policy=always` at engine start) | **missing** |
| 13 | There is no engine-wide memory cap and no default per-container limit. Podman on Linux has none either, so this is a gap against Docker Desktop (whose VM caps it), not against Podman. The real difference is what happens at exhaustion: on Linux the kernel OOM-kills, on Windows commit runs out for every process of the desktop. That end was never reached in CI (workloads.md). A container without `--memory` took 11 GB in 16 s (host free 12.8 → 5 GB). | W (L like Podman) | edge (vs Podman), surprise (vs Docker Desktop) | low (DoS of the desktop) | measured: workloads 46782600538; doc: ADR 0038 "Engine-wide memory cap … is a follow-up" | S (launcher option that writes `/libpod_parent` `memory.max`) | **missing** |
| 14 | Foreign-architecture images do not run: `--platform linux/arm64` fails with `Exec format error` (there is no binfmt_misc in the Sentry). Multi-arch builds through qemu fail too. | W+L | surprise | none | measured: ci 47810667627 (clean-machine and linux jobs, ARM64 info line) | L | gw:sentry-foreign-arch-containers (next; its note "not yet confirmed in CI" is stale) |
| 15 | Windows reports `/proc/meminfo` MemTotal as a fixed 2 GB, whatever the host has. Inferred, not measured: JVMs without `-Xmx` or a limit size their heap from it (default ¼ = 512 MB), and `free`, `top` and database auto-tuning read it too. `podman stats` showed a 12.88GB limit in ADR 0038's probe, so `sysinfo` may differ from `/proc/meminfo` (unverified). | W | surprise | none | measured on the candidate: workloads 47810680525, oom `guest-meminfo` "MemTotal: 2097152 kB"; code: `usage.MinimumTotalMemoryBytes` | S | **missing** |
| 16 | Some events are lost: `podman events` (file logger) dropped container start events while probes wrote to the event file. ADR 0017 works around it for healthchecks only, and the mechanism is still open. Tools that follow events could miss state changes (which tools are affected is unverified). | W+L | surprise | none | measured: runs 47515385863, 47519757862 (ADR 0017) | M | **missing** (pp:engine-healthcheck-missed done, workaround only) |
| 17 | Some speed costs remain (against native Podman: unmeasured; figures are against gVisor on Linux). Java start is 3.1–4.1× gVisor-on-Linux, a steady postgres start 1.8–2.2×, a first start after a pull 3.7–4.4×. Cold pulls are slow, and an interrupted pull makes the retry slower. Network throughput is a user-space NAT with two netstacks. | W (L: gVisor's usual cost) | surprise | none | measured: 3zb (windows-profile 47458623913); doc: README | L | gw:ops-merge-speed-gate (gate, done) |
| 18 | On the Linux engine, CPU caps undershoot: `--cpus 0.5` gives 0.30–0.41 cores. `--cpu-shares` is not measured on Linux. | L | surprise | none | measured: 47218246948 | M | pp:engine-linux-cpu-cap-undershoot (next) |
| 19 | The Linux engine reports the wrong mode: `Host.Security.Rootless: false` although it runs rootless on the host. Tools that check that flag pick the wrong uid strategy (agent-workspace remaps and cannot write its binds). Info has no `SecurityOptions` either (stock Podman behaviour). | L | surprise | none | measured: run 47218280681; doc: agent-workspace.md | M (needs a Podman change or a documented probe) | **missing** |
| 20 | The engine has no systemd. Quadlet, `podman generate systemd`, `auto-update`, transient healthcheck timers and the journald log and events backends are unavailable. Healthchecks run from the engine's own loop. Running systemd inside containers is untested. | W+L | edge (W), surprise (L, for Quadlet users) | none | doc: ADR 0011, `engine/containers.conf` | L (by design) | pp:engine-healthcheck-scheduler (done); rest **missing** (decide: document as out of scope) |
| 21 | The healthcheck loop schedules only on `.Config.Healthcheck.Interval`. Startup healthchecks (`--health-startup-*`) and `--health-on-failure` timing are unverified. A missed start is caught within 5 s by the reconcile. | W+L | edge | none | code: `engine/healthcheck-loop.sh:33`; unverified | S | **missing** (covered by row 25) |
| 22 | UPX-packed programs crash in every Windows mode, because the stub copies its own patched code and runs the copy. Raw system calls in W+X JIT code are not supported (ADR 0030). Data in `.text` that looks like code can be patched (OpenSSL tables did break, now avoided by the ADR 0042 heuristic), so silent corruption of unusual binaries stays possible. | W | surprise (UPX), edge (rest) | none | doc: gw results 3x, 3n, ADR 0030/0042 | M | gw:platform-upx-anon-rx-segv (next); data-in-text has no open node |
| 23 | Resource controls accepted but not enforced: `--blkio-weight`, `--blkio-weight-device` and `--memory-reservation` (each prints a line on the container's stderr, not a Podman warning); `--memory-swap` (no swap accounting; Podman itself warns). Podman refuses the `--device-*-bps`/`iops` limits outright (no block devices). | W+L | edge | none | measured: ADR 0038 (run 46852278608), oom workload | L (io), S (doc) | pp:engine-memory-limit-not-enforced (done, by design) |
| 24 | The Sentry's own system-call work is outside the CPU cap. A system-call-heavy container under `--cpus 0.5` took about 0.6 more cores of runsc.exe. | W | edge | low (CPU DoS) | measured: ADR 0038 Consequences | L | **missing** (or accept in an ADR) |
| 25 | Many features have no CI evidence: `--restart` within an engine's life, `podman secret`, `kube play`, push/login to a private registry and auth through the remote API, `--network none`, `--internal` network egress, `--dns`, `--add-host`, `--sysctl`, `-P` and port ranges, `--log-driver journald`/`none`, `--log-opt`, detach keys, `checkpoint`/`restore` (CRIU is absent in gVisor, so it likely fails), `--device` (`/dev/fuse`, `/dev/net/tun`), `podman stats` CPU, network and block columns, `podman top`, `podman cp`, `volume create --opt`, `--storage-opt size`, `--ipv6` networks. | W+L | surprise (unknown) | unknown | unverified (no CI hits for most) | M | **missing** (one probe sweep against the baseline) |
| 26 | User namespaces: there are no id-mapped mounts (MOUNT_ATTR_IDMAP gives EINVAL, so the `:idmap` volume option and Podman's id-mapped paths fall back or fail). `--userns=auto` fails; the baseline, which uses the engine's config, fails it too, so the cause is likely config (a missing `containers` subuid/subgid range is a guess: the run's details were not checked). | W+L | edge | none | measured: probe `info.userns.auto` (47810672992); doc: isolation.md "What stays different" | S-M (userns=auto, once the cause is known), L (idmap) | **missing** |
| 27 | Keyrings are partial: no thread or process keyrings, keys cannot be stored, and `add_key` gives ENOSYS. Because the Sentry never frees a keyring, the engine runs with `keyring = false`, so containers get no session keyring of their own (Podman on Linux gives each one). | W+L | edge | low | measured: probes `sys.keyctl.*`, soak 47218265336; doc: release-next notes | S-M (key release in the Sentry) | **missing** (gw key release) |
| 28 | `io_uring` gives ENOSYS. MariaDB falls back to libaio; apps that require io_uring fail. | W+L | edge | none | measured: mariadb workload (46779341886) | L | **missing** (accept) |
| 29 | There is no GPU or host device access: no nvproxy on Windows, the Linux engine runs without it, and there are no block devices. `--gpus` and `--device /dev/dri` workloads do not run. | W+L | surprise (ML users) | none | doc: ADR 0038 (no block devices); spec device list; unverified for `--gpus` | L | **missing** (owner decision: in or out of scope) |
| 30 | Network: no IPv6 beyond loopback, no ICMP to the internet (`ping 8.8.8.8` fails; `ping 127.0.0.1` works), no multicast. `--network host` is the engine's namespace, not the Windows or Linux host. | W+L | surprise (ping as a connectivity check), edge (rest) | none | doc: ADR 0014; probe `info.priv.ping` targets 127.0.0.1 only; acceptance comment l.94 | M | **missing** |
| 31 | No egress policy per container. All container traffic leaves as the user through `runsc.exe`, so the Windows Firewall and corporate per-app rules see one identity. There is no host-side per-container filter like host iptables on Linux. Inside the engine, netavark's isolation rules work. | W (L similar) | edge | low-med | measured: `net.cross.*`, `info.net.egress*` (47810672992); doc: ADR 0014 | M | **missing** (owner decision) |
| 32 | Some `/proc` and `/sys` content is synthetic or missing: `/proc/self/status` has no `Seccomp_filters`, and `/sys` is sparse, which affects lscpu, perf, eBPF and sensors. Under seccomp=unconfined, `add_key` gives EACCES where Linux gives EFAULT. The firewall dump (nft and iptables rules plus route and address lines) has 110 lines against 198 on the nested baseline; what differs is not analysed, and the isolation rows still match. | W+L | cosm/edge | none | measured: info rows `seccomp.filters`, `sys.unconfined.add_key`, `fw.rules-count` (47810672992) | M | **missing** (low priority) |
| 33 | Ownership on the Linux engine: the owners of symlinks, fifos, sockets and devices, and any lchown of a symlink, keep the default owner. The owner xattr cannot be set by applications (ENOTSUP; Linux gives ok). | L | edge | none (prevents setuid forging) | measured: accepted rows `chown.*`, `owner.*.create-symlink`, `info.owner.*.forge.*` | L | gw ADR 0041 (by design) |
| 34 | The share shows Windows-made files as `0777` to every container user (Docker Desktop's view). On Linux, host modes and owners apply. Any non-root container user can write anything Windows put there. | W | edge | low | doc: ADR 0010, agent-workspace.md | S (opt-in strict modes) | pp:engine-share-non-root (done, by design) |
| 35 | Admin or root needs: none on Windows. Linux on Ubuntu 23.10 and later needs a root sysctl once (`apparmor_restrict_unprivileged_userns=0`). | L | edge | low (turns the AppArmor userns restriction off host-wide) | doc: README Linux | M (an AppArmor profile for the binary instead) | **missing** |
| 36 | Not covered by CI: sleep and resume, a network change, a host CPU without XSAVE, a real OOM end of an unlimited container, a 90-minute soak in the rewrite modes. | W | edge (unknown) | none | doc: workloads.md "owner checks" | S each | pp:ci-owner-sleep-resume (next) |
| 37 | Docs are behind the runs. The `workloads.md` verdict still says testcontainers and oom fail (run 47810680525: all 10 pass in all modes). `isolation.md` §1 still says the lockdown token is "untested" (ADR 0040 made it the default). Its HTTPS flake line predates the ADR 0042 fix (results 3n). §2 opens with the pre-ADR 0038 state. | W+L | cosm | none | runs and ADRs above | S | **missing** (doc pass) |
| 38 | `podman machine` commands mean nothing here; the engine carries a `hyperv` machine marker for the port and path logic. Compose is the pinned docker-compose 2.29.7, so newer compose-file features may be missing (unverified). | W+L | cosm/edge | none | doc: README, ADR 0010 | S | **missing** (doc) |

## Sections

### Podman CLI and API surface
Measured working, in acceptance, the app check, workloads and clean-machine of run 47810667627:
- pull, run, exit codes, TTY, build (apt), bind mounts, ports, compose, persistence, pods, inspect and `--format json`, logs, exec, stats (memory), save/load/export, healthchecks (Interval) and compose `service_healthy` and `--wait`;
- the docker CLI over the pipe and the socket;
- Testcontainers with Ryuk;
- mounting the Docker socket.

Not exercised in CI: row 25. Checkpoint/restore, Quadlet/systemd and auto-update are expected not to work (rows 20 and 25).

Signals: graceful stop (SIGTERM, a kill after 60 s) is documented, and `kill` appears in CI scripts. `--stop-signal`, `--stop-timeout`, `--sig-proxy` and detach keys have no CI hits (row 25).

### Flags accepted but ignored or weakened (confirmed only)
- Measured, with a line on the container's stderr: `--memory-reservation`, `--blkio-weight`, `--blkio-weight-device`. Podman itself refuses the `--device-*-bps`/`iops` limits (there are no block devices).
- Measured: `--memory-swap`. There is no swap accounting, and Podman warns.
- Code-read: the host IP in `-p HOSTIP:host:ctr`, and binding to a LAN address. The listener is always on 127.0.0.1 (row 9).
- Code-read: `-p .../udp` is refused by the forwarder; whether `run` fails or carries on is unverified (row 9).
- Weakened, measured: `--cpus` on Linux (60–80 %, row 18). On Windows the Sentry's work escapes the cap (row 24).
- Config: `--restart` does not apply across engine restarts (row 12).
- Config: `:z`/`:Z` SELinux labels and AppArmor options are no-ops (no LSM in the Sentry). This is n/a; Podman on non-SELinux hosts behaves the same.

### Compose, pods, networks
Compose and pods work (measured). Bridge networks match Linux in every probe row: cross-network blocking, DNS, same-network reach, dummy links under `--privileged`.

The gaps are at the edge toward the host:
- ports are loopback-only, TCP-only and IPv4-only (row 9);
- containers cannot reach host loopback (row 10);
- no ICMP or IPv6 egress (row 30);
- `--network host` is the engine's namespace (row 30);
- no egress policy per container (row 31).

macvlan and ipvlan are n/a (no host interfaces).

### Volumes and bind mounts
Volumes live in the store and behave as on Linux (measured: owner and chown rows, ENOSPC, recovery, the reserve).

Binds are limited to one share (row 11). Inside the share:
- junction and symlink escapes, `..`, hard links across the share and reserved names are contained (measured);
- modes are 0777 for files Windows made (row 34);
- folders that existed before are case-insensitive (row 11).

On the Linux engine, special-file owners are an accepted difference (row 33).

### Images
- Measured: build, pull and save/load work.
- Measured: foreign architectures fail (row 14).
- Private registries, auth, push, mirrors and custom CAs are unverified and, for proxies and CAs, not configurable (rows 7, 25).
- Short names resolve to docker.io (ADR 0005, by choice).

### Resource limits
- Enforced: memory with OOM (exit 137), pids, `--cpus`/quota, cpuset and cpu-shares on Windows; memory, pids and CPU on Linux (CPU undershoots there). Measured, ADR 0038.
- Gaps: rows 13, 18, 23 and 24. `/proc/meminfo` misreports memory on Windows (row 15).
- The engine's own work is not limited: the Sentry heap, image pulls in the root cgroup, and its system-call work.

### Rootless semantics, user namespaces, capabilities, seccomp, keyrings, /proc, time
- Capabilities (default, drop-all and privileged), crun's seccomp profile, no-new-privileges, setuid, `--user`, `--read-only`, ulimits and the uidmap of `--userns` all match. Measured on all five targets.
- Gaps: rows 19, 26, 27 and 32.
- Clocks, timers and sleeps behave correctly (gw results 3d). Sleep and resume are untested (row 36).

### Isolation summary
- **Container ↔ container:** equal to Linux at the Linux ABI (probes). On Windows, NT-level isolation depends on rows 3, 5 and 6.
- **Container ↔ engine:** equal to Linux. The API is on a unix socket only (measured, `api-not-reachable-from-container`). Mounting the socket gives control, as on Linux. One likely exception, read from code and unprobed: the gateway forwarder API looks open to every container (row 4).
- **Engine ↔ Windows host:**
  - Lockdown token stubs cannot open the user's files, registry, pipes or processes (measured).
  - The stubs keep network access by default (row 3). v0.7.0 has no switch for this; `pin-post070` adds the AppContainer opt-in.
  - `runsc.exe` itself is unconfined (row 1).
  - The kernel attack surface stays open (row 2).
  - Other Windows users cannot reach the engine or its data (CI isolation test).
  - Processes of the same Windows user can read and modify the store and debug `runsc.exe`. This matches rootless Podman on Linux.
- **What an escape from the Sentry reaches:** everything the Windows user can do. No admin is needed for the product, so no admin rights are exposed beyond the user's.
- **Linux engine:** real gVisor with a seccomp-confined Sentry, rootless. It is a stronger boundary than stock rootless Podman. Its gaps are config and parity gaps, not isolation gaps, apart from row 4 (code-read, unprobed).
- **Defender/EDR:** row 8. CI cannot see it.

### Inherited from Podman (not podman-portable gaps; unranked)
- `docker info -f {{.OSType}}` and `{{.SecurityOptions}}` fail, because the `docker` shim is the podman client (measured in agent-workspace.md).
- There is no BuildKit or `docker buildx` (Podman uses buildah).
- `docker context` is absent.
- The events and log backends differ from Docker's.

These are the same with `podman-docker` on Linux.

## Tree nodes to add

podman-portable (pp):
- `engine-proxy-ca-registry-config`: pass `HTTP(S)_PROXY`/`NO_PROXY` to the engine; persistent `registries.conf.d`, `certs.d` and extra CAs from the instance folder (row 7).
- `engine-restart-policy-on-start`: start `always`/`unless-stopped` containers when the engine starts; optionally start the engine at logon (row 12).
- `launcher-engine-memory-cap`: an option (perhaps a default) for `memory.max` of `/libpod_parent` (row 13).
- `launcher-host-loopback-option`: an opt-in `--host-loopback` (row 10).
- `launcher-multiple-shares`: several share roots, or changing the share without ending containers (row 11).
- `engine-events-dropped`: find why the file events follower drops events, or switch the backend (row 16).
- `engine-rootless-report`: the Linux engine's `Host.Security.Rootless`; document a probe or patch the report (row 19).
- `engine-userns-auto`: a subuid/subgid range for `--userns=auto` (row 26).
- `ci-cli-surface-sweep`: a probe group against the baseline for row 25's flags, including UDP and host-IP publish and a forwarder probe on `10.0.2.2:80`.
- `docs-refresh-isolation-workloads`: the stale verdicts (row 37) and the README notes for rows 9, 15, 20 and 38.
- Owner decisions: GPU and devices in scope or not (row 29); per-container egress policy (row 31); Quadlet/systemd documented as out of scope (row 20).

gvisor-windows (gw):
- `net-forwarder-api-auth`: limit expose/unexpose to the engine itself, for example with a token or a separate gateway port that containers cannot reach (row 4).
- `net-udp-publish`: UDP published ports in winnat and the forwarder (row 9).
- `net-publish-host-ip`: honour the host IP of `-p`, opt-in for non-loopback, and a `::1` listener (row 9).
- `platform-stub-recycle-per-cgroup`: recycle a stub only within the same container cgroup (row 5).
- `sentry-shared-pages-hostile-audit`: audit the thread pages and control area as hostile input (row 6).
- `sentry-meminfo-windows`: MemTotal from host physical memory or the commit limit (row 15).
- `sentry-keyring-release`: free keys and keyrings so `keyring = false` can go (row 27).
- Optional: `net-ipv6-icmp-egress` (row 30); `sentry-proc-sys-parity` (row 32).

Updates to existing nodes:
- gw `sentry-foreign-arch-containers`: now measured as failing (ci 47810667627, `Exec format error` on Windows and Linux).
- gw `platform-stub-blocked-by-defender`: reconcile with 3zb's "Defender detections: none" (exclusion or withdrawn detection?) and record the supported setup.
- gw `platform-appcontainer-stubs-default`: attach podman-portable end-to-end evidence once the `ac-evidence` runs complete; they are queued or in startup_failure as of this audit.
