# Roadmap

Everything between the GENERATED markers is rebuilt from `roadmap/nodes.yaml`; edit that file, not the regions. Text outside the markers is kept.

## Legend

<!-- BEGIN GENERATED: legend -->
```mermaid
flowchart TB
    %% legend
    subgraph lg_g0["Done: colour is the rating"]
        direction LR
        lg_s0["✔ very successful"]
        lg_s1["✔ successful, or fixed"]
        lg_s2["✔ mixed"]
        lg_s3["✔ bad (regression)"]
        lg_s4["✔ done, not rated"]
    end
    subgraph lg_g1["Closed"]
        direction LR
        lg_s5["✖ dead end"]
        lg_s6["↷ superseded"]
    end
    subgraph lg_g2["Open: colour is the state"]
        direction LR
        lg_s7["▶ in progress"]
        lg_s8["⏳ built, waiting"]
        lg_s9["○ next"]
        lg_s10["⛔ blocked"]
        lg_s11["⏸ parked"]
        lg_s12>"⚠ open, never rated"]
    end
    subgraph lg_shape["Shape: kind"]
        direction LR
        lg_k0["○ feature"]
        lg_k1[/"○ experiment"/]
        lg_k2["○ tooling"]
        lg_k3>"⚠ defect"]
        lg_k4{{"○ owner-decision<br/>(open, not drawn)"}}
        lg_k5{{"✔ owner-decision<br/>(decided)"}}
    end
    subgraph lg_edge["Arrow (in the trees every arrow points down, forward in time)"]
        direction LR
        lg_e0a["prerequisite"]
        lg_e0b["depends on it"]
        lg_e1a["old design"]
        lg_e1b["replaced by"]
        lg_e2a["rated node"]
        lg_e2b["qualified by a later finding"]
    end
    lg_g0 ~~~ lg_g1 ~~~ lg_g2 ~~~ lg_shape ~~~ lg_edge
    lg_e0a --> lg_e0b
    lg_e1a -.-> lg_e1b
    lg_e2a -.-> lg_e2b
    linkStyle 6 stroke:#e69500,stroke-width:3px,stroke-dasharray:2 3
    classDef vsucc fill:#2e9e4f,stroke:#1b6b34,color:#fff
    classDef succ fill:#bfe8c8,stroke:#2e9e4f,color:#111
    classDef mixed fill:#ffd37a,stroke:#c98a00,color:#111
    classDef bad fill:#f28b82,stroke:#b3261e,color:#111
    classDef dead fill:#e6e6e6,stroke:#777,stroke-dasharray:5 5,color:#555
    classDef inprog fill:#a8cdf5,stroke:#1f6fc5,color:#111
    classDef next fill:#fff,stroke:#333,color:#111
    classDef blocked fill:#fff,stroke:#b3261e,stroke-dasharray:2 2,color:#111
    classDef parked fill:#f3f3f3,stroke:#999,color:#555
    classDef unrated fill:#fff,stroke:#333,stroke-dasharray:1 3,color:#111
    classDef gate fill:#d9c2f0,stroke:#7b3fb5,color:#111
    classDef decided fill:#ece0f7,stroke:#7b3fb5,stroke-dasharray:2 2,color:#111
    classDef finding fill:#ffe0b2,stroke:#d84315,stroke-width:2px,color:#111
    classDef waiting fill:#e3f2fd,stroke:#1f6fc5,stroke-dasharray:5 5,color:#111
    class lg_s0 vsucc
    class lg_s1 succ
    class lg_s2 mixed
    class lg_s3 bad
    class lg_s4 unrated
    class lg_s5,lg_s6 dead
    class lg_s7 inprog
    class lg_s8 waiting
    class lg_s9,lg_k0,lg_k1,lg_k2,lg_e0a,lg_e0b,lg_e1a,lg_e1b,lg_e2a,lg_e2b next
    class lg_s10 blocked
    class lg_s11 parked
    class lg_s12,lg_k3 finding
    class lg_k4 gate
    class lg_k5 decided
```

Owner calls are the purple shape. A decided owner call is drawn; an open one is not, and is listed under *Waiting on the owner*. The prefix on an overview box is its track. A prerequisite implied by a longer chain is not drawn; the node tables keep every edge.
<!-- END GENERATED: legend -->

## Ratings

<!-- BEGIN GENERATED: ratings -->
5 of 12 rated nodes are confirmed by the owner.

Not yet confirmed: `ci-workload-agent-workspace`, `release-next`, `release-v070`, `engine-limits-linux-measured`, `ci-soak-with-limits`, `ci-proxy-repro`, `engine-proxy-ca-registry-config`.
<!-- END GENERATED: ratings -->

## Overview

<!-- BEGIN GENERATED: overview -->
```mermaid
flowchart TB
    subgraph bd_0["Week 48, 2026 (23-29 Nov)"]
        launcher_single_exe["launcher · ✔ One exe,<br/>one engine per user"]
        launcher_linux["launcher · ✔ Linux<br/>launcher on rootless<br/>runsc"]
        engine_runsc_pinned["engine · ✔ runsc<br/>pinned from gvisor-<br/>windows"]
        release_asset_names{{"release · ✔ Release<br/>files without versions"}}
        ci_linux_distro_matrix["ci · ✔ Linux<br/>distributions tested"]
        launcher_first_run_unpack[/"launcher · ✔ Smaller<br/>first-run unpack"/]
        launcher_easy_upgrades["launcher · ✔ Easy<br/>upgrades"]
        ci_app_check["ci · ✔ App check in CI"]
    end
    subgraph bd_1["Week 49, 2026 (30 Nov - 6 Dec)"]
        ci_workload_agent_workspace[/"ci · ✔ agent-workspace<br/>on the docker shim"/]
    end
    subgraph bd_2["Week 50, 2026 (7-13 Dec)"]
        engine_appcontainer_default_evidence[/"engine · ✔<br/>AppContainer stubs<br/>through podman-<br/>portable's gates"/]
        engine_proxy_ca_registry_config["engine · ✔ Proxy, CA<br/>and registry settings"]
        ci_wl_hard_apps[/"ci · ✔ Harder apps as<br/>workloads"/]
        engine_win_jit_double_map>"engine · ✔ Double-<br/>mapped JIT code<br/>crashes"]
    end
    subgraph bd_3["Week 51, 2026 (14-20 Dec)"]
        release_v090["release · ✔ Release<br/>v0.9.0"]
    end
    subgraph bd_4["Week 52, 2026 (21-27 Dec)"]
        ci_cleanstorm_gate["ci · ✔ cleanstorm is a<br/>regular gate"]
        release_v0100["release · ✔ Release<br/>v0.10.0"]
        ci_fs_census["ci · ✔ Weekly %fs<br/>census"]
        release_v0110["release · ✔ Release<br/>v0.11.0"]
    end
    launcher_single_exe ~~~ launcher_linux
    launcher_single_exe ~~~ engine_runsc_pinned
    launcher_single_exe ~~~ release_asset_names
    launcher_linux ~~~ ci_linux_distro_matrix
    engine_runsc_pinned ~~~ launcher_first_run_unpack
    release_asset_names ~~~ launcher_first_run_unpack
    ci_linux_distro_matrix ~~~ launcher_easy_upgrades
    launcher_first_run_unpack ~~~ ci_app_check
    launcher_easy_upgrades ~~~ ci_workload_agent_workspace
    ci_app_check ~~~ ci_workload_agent_workspace
    ci_workload_agent_workspace ~~~ engine_appcontainer_default_evidence
    ci_workload_agent_workspace ~~~ engine_proxy_ca_registry_config
    ci_workload_agent_workspace ~~~ ci_wl_hard_apps
    engine_appcontainer_default_evidence ~~~ engine_win_jit_double_map
    engine_proxy_ca_registry_config ~~~ engine_win_jit_double_map
    ci_wl_hard_apps ~~~ engine_win_jit_double_map
    engine_win_jit_double_map ~~~ release_v090
    release_v090 ~~~ ci_cleanstorm_gate
    release_v090 ~~~ release_v0100
    release_v090 ~~~ ci_fs_census
    ci_cleanstorm_gate ~~~ release_v0110
    release_v0100 ~~~ release_v0110
    ci_fs_census ~~~ release_v0110
    launcher_single_exe --> launcher_linux
    launcher_linux --> ci_linux_distro_matrix
    launcher_first_run_unpack --> launcher_easy_upgrades
    ci_linux_distro_matrix --> ci_app_check
    ci_wl_hard_apps --> engine_win_jit_double_map
    release_v090 --> release_v0100
    release_v0100 --> release_v0110
    classDef vsucc fill:#2e9e4f,stroke:#1b6b34,color:#fff
    classDef succ fill:#bfe8c8,stroke:#2e9e4f,color:#111
    classDef mixed fill:#ffd37a,stroke:#c98a00,color:#111
    classDef bad fill:#f28b82,stroke:#b3261e,color:#111
    classDef dead fill:#e6e6e6,stroke:#777,stroke-dasharray:5 5,color:#555
    classDef inprog fill:#a8cdf5,stroke:#1f6fc5,color:#111
    classDef next fill:#fff,stroke:#333,color:#111
    classDef blocked fill:#fff,stroke:#b3261e,stroke-dasharray:2 2,color:#111
    classDef parked fill:#f3f3f3,stroke:#999,color:#555
    classDef unrated fill:#fff,stroke:#333,stroke-dasharray:1 3,color:#111
    classDef gate fill:#d9c2f0,stroke:#7b3fb5,color:#111
    classDef decided fill:#ece0f7,stroke:#7b3fb5,stroke-dasharray:2 2,color:#111
    classDef finding fill:#ffe0b2,stroke:#d84315,stroke-width:2px,color:#111
    classDef waiting fill:#e3f2fd,stroke:#1f6fc5,stroke-dasharray:5 5,color:#111
    class launcher_single_exe,launcher_linux,engine_runsc_pinned,ci_linux_distro_matrix,launcher_first_run_unpack,launcher_easy_upgrades,ci_app_check,engine_appcontainer_default_evidence,ci_wl_hard_apps,ci_cleanstorm_gate,ci_fs_census unrated
    class release_asset_names decided
    class ci_workload_agent_workspace,release_v090,release_v0100,release_v0110 mixed
    class engine_proxy_ca_registry_config,engine_win_jit_double_map succ
```
<!-- END GENERATED: overview -->

## In plain words

<!-- BEGIN GENERATED: plain-words -->
| title | status | in plain words |
|---|---|---|
| One exe, one engine per user | ✔ done · unrated | One download that unpacks runsc and the Podman engine image on first start and runs a single engine per user, guarded by a mutex, a state file and the pipe name. |
| Linux launcher on rootless runsc | ✔ done · unrated | The same launcher source builds a Linux binary that runs the engine in a rootless runsc, with a supervisor that relays client connections into the sandbox. |
| Smaller first-run unpack | ✔ done · unrated | The podman-portable binary unpacked about 830 MB on the first start of each version and never removed old version folders; the engine root is now an allowlist from the same pinned image, and old versions are removed. |
| Easy upgrades | ✔ done · unrated | A newer exe replaces the running engine of an older version with one command, keeping images, containers, volumes and the shared folder, and refreshes the installed podman and docker. |
| Cap the engine memory | ○ next | An option (maybe a default later) that limits how much memory all containers together can take, so one container cannot starve the whole desktop. |
| Opt-in host localhost access | ⛔ blocked | An opt-in launcher flag lets containers reach services on the host's localhost, only for a list of allowed ports. |
| Several shared folders | ○ next | More than one folder can be shared with containers, or the share can change without ending every container. |
| Android instance in the launcher | ○ next | podman-portable android start\|stop\|status runs Android (redroid) in its own engine instance with the Android runsc flags and device nodes, so the user's other containers are unaffected (ADR 0025). |
| adb over the published port | ⚠ open | With redroid nested in the engine, adb connect 127.0.0.1:5555 on the published port accepts the TCP connection but the adb session stays offline, so scrcpy gets no frames. Fix before the android release. |
| Two engines of one user | ○ next | Check that the default engine and the android instance of one user run side by side on windows-nat without host-port or DNS forwarding clashes. |
| runsc pinned from gvisor-windows | ✔ done · unrated | The runsc inside the bundle is built from one gvisor-windows commit named in GVISOR_WINDOWS_REF; the dependency is one way, and that repo never refers back. |
| Proxy, CA and registry settings | ✔ done · successful | Pulls work behind a corporate proxy or a TLS-inspecting gateway, and registry mirrors, insecure registries and extra CA certificates survive an engine restart. |
| Linux engine reports wrong mode | ⚠ open | On the Linux engine podman info says Rootless: false although the engine runs rootless, so tools that check it pick the wrong user mapping. |
| Make --userns=auto work | ⚠ open | podman run --userns=auto works instead of failing. |
| GPU and devices in scope? | ○ next | The owner decides whether GPU and host device access (--gpus, --device /dev/dri) is in scope or documented as out. |
| Per-container network egress policy? | ○ next | The owner decides whether containers need a per-container outbound filter, since all traffic leaves as the user through runsc.exe. |
| Quadlet and systemd out of scope? | ○ next | The owner decides to document Quadlet, podman generate systemd and auto-update as not supported, because the engine has no systemd. |
| AppContainer stubs through podman-portable's gates | ✔ done · unrated | Evidence for making AppContainer stubs (gvisor-windows ADR 0050) the default in the next release: podman-portable's own gates and a dev-VM run with WINSTUB_SANDBOX=appcontainer. |
| Check text cache 256 MB against soak | ○ next | The engine's start-up speedup raises the text cache default to 256 MB, which adds about 330 MB; the podman-portable oom and soak workloads must pass against it before it is merged into a release. |
| Double-mapped JIT code crashes | ✔ fixed | Runtimes that map their JIT code twice from one shared memory object (one view writable, one executable) crash at start on Windows: .NET with W^X and Erlang's BEAM JIT; both run when the code is mapped once. |
| ClickHouse server starts slowly | ⚠ open | The ClickHouse server answers its first query after 2 to 5 minutes on Windows, against 3 seconds on the Linux engine; it then works. |
| .NET starts slowly on Windows | ⚠ open | The ASP.NET sample answers its first request after 5 to 7 seconds on Windows, against 2.6 seconds on the Linux engine. |
| Slow healthcheck probes in rewrite modes | ⚠ open | Each healthcheck probe the engine runs (podman inspect plus podman healthcheck run) takes seconds on Windows, most in the rewrite modes, so checks run less often than their interval asks. |
| Engine API hung after podman cp | ⚠ open | Once, in rewrite mode, the engine stopped answering API calls right after copying a directory out of a container with podman cp; the engine itself kept running. |
| Engine busy between containers | ⚠ open | After a container exits, the Linux engine keeps using up to a third of a core for some seconds although nothing runs. |
| Android apps via redroid | ▶ in progress | Run Android (redroid, Android as a container) inside the engine, so Android apps run on Windows and Linux without a VM or admin rights. |
| Cheaper container teardown: which option | ○ next | The owner picks how to cut the engine's cost of ending containers and execs: a shorter Podman exit_command_delay than the default 300 s, so exec cleanups do not come back as a burst five minutes later, and cheaper network setup and teardown per container. |
| Busy containers starve the engine | ⚠ open | A container whose processes keep every CPU busy and that has no CPU limit leaves the Windows engine almost no CPU: starting another container takes about 20 s native and about 80 s in the rewrite modes (v0.11.0: no answer within an hour in the rewrite modes). Workaround: --cpus below the CPU count. Top priority after v0.11.1 (owner, 2026-12-30). |
| Firefox crashed once in rewrite mode | ⚠ open | Once, in the v0.11.2 release gates, Firefox run as root in the hard workload crashed with a segfault (exit 139) in rewrite mode; it passed in the other modes of that run and in every repeat on both v0.11.2 and v0.11.1. |
| Release files without versions | ✔ done · n/a | A release has one file per platform with no version in its name, plus SHA256SUMS, NOTICE, LICENSE and the README; it stays a pre-release. |
| Release v0.9.0 | ✔ done · mixed | v0.9.0 ships proxy and CA configuration, restart policies after an engine restart, per-container keyrings, catatonit as pid 1, .NET, RabbitMQ, gdb and strace on Windows, the native %fs fix, CPU charging by host time and faster large-program starts; known issues: a freeze under heavy exec load (also in v0.8.0), a rare exec that never returns, ClickHouse's ptrace workaround. |
| Release v0.10.0 | ✔ done · mixed | v0.10.0 fixes v0.9.0's freeze under heavy exec load, costs less host memory per engine process, fails only the guest when host commit runs out and patches large programs faster; known issues: the engine can stay stuck at the host-commit edge, commit exhaustion, unrewritten %fs sites, compose output cut, a rare exec that never returns, ClickHouse's ptrace workaround. |
| Release v0.11.0 | ✔ done · mixed | v0.11.0 keeps the engine alive when its own containers use up the host's commit, proves which %fs accesses are safe after a lost base, fixes network create failing after about 70 network cycles and keeps the API forwarder accepting; known issues: the engine can still stay stuck at about 700 busy execs, slower healthchecks on the owner's fxsave PC, a rare exec that never returns, ClickHouse's self-check. |
| Release v0.11.2 | ▶ in progress | v0.11.2 is a hotfix of v0.11.1: a container that keeps every CPU busy no longer starves the engine (compute-bound guest threads run two priority levels below the engine, gvisor-windows ADR 0088). |
| Linux distributions tested | ✔ done · unrated | CI runs the Linux launcher on Ubuntu 22.04, 24.04 and 26.04 and on Fedora with SELinux enforcing in a VM, and measures API latency. |
| App check in CI | ✔ done · unrated | CI fails when Java, postgres (restart, published port from the host) or nginx break, in every Windows mode and on Linux. |
| agent-workspace on the docker shim | ✔ done · mixed | lhns/agent-workspace (coding agents in containers) runs its Windows launcher, its compose file and its own tests against the launcher's docker, as a standard user, in a dispatch-only workflow; pi works, the other harnesses hit gvisor-windows gaps. |
| Sleep and resume with containers running | ○ next | Containers keep working after the PC sleeps and resumes, and after a network change; CI cannot do this, so the owner checks it on a real machine. |
| agent-workspace menus on a real terminal | ○ next | The arrow-key harness and resume menus of agent-workspace work through podman-portable's docker on a real Windows terminal; CI has no terminal, so the owner checks them. |
| Harder apps as workloads | ✔ done · unrated | Seventeen harder apps (JITs, databases, brokers, debuggers, a UPX-packed binary) run as workloads in the three Windows modes, on the Linux engine and on the runner's Docker as a control; 12 of 16 pass everywhere and their checks gate. |
| Stage ClickHouse seccomp profile on Linux | ⚠ open | On the Linux engine the hard-app job does not copy seccomp-noptrace.json into the shared folder, so the ClickHouse workaround rows (clickhouse-noptrace-select-1, -clean-stop) fail with no such file; a test gap, not the engine. |
| cleanstorm is a regular gate | ✔ done · unrated | The exec-burst workload cleanstorm (200, 400, 700 execs whose cleanups fire together) runs in the all set: no-livelock gates in every round; no-wedge, no-starvation and no-engine-death (no engine panic or fatal error) gate rounds 200 and 400; round 700 is info (host commit limit). |
| Weekly %fs census | ✔ done · unrated | Once a week (fs-census.yml) the all and hard sets run in rewrite mode with the census switch on, so every unrewritten %fs instruction that runs traps; one whose bare address is mapped, or a missed site, fails the run. |
<!-- END GENERATED: plain-words -->

## Ready now

<!-- BEGIN GENERATED: ready-now -->
**windows-ci**

- `launcher-engine-memory-cap`: Cap the engine memory
- `launcher-multiple-shares`: Several shared folders
- `engine-textcache-256-memory-check`: Check text cache 256 MB against soak
- `engine-win-clickhouse-slow-start`: ClickHouse server starts slowly
- `engine-win-dotnet-slow-start`: .NET starts slowly on Windows
- `engine-win-healthcheck-probe-cost`: Slow healthcheck probes in rewrite modes
- `engine-win-api-hang-after-cp`: Engine API hung after podman cp
- `engine-win-busy-container-starves-engine`: Busy containers starve the engine
- `launcher-two-nat-engines`: Two engines of one user
- `engine-win-firefox-rewrite-segv-rare`: Firefox crashed once in rewrite mode

**linux-ci**

- `engine-rootless-report`: Linux engine reports wrong mode
- `engine-userns-auto`: Make --userns=auto work
- `engine-linux-idle-sentry-cpu`: Engine busy between containers
- `ci-linux-clickhouse-noptrace-profile`: Stage ClickHouse seccomp profile on Linux
- `launcher-android-instance`: Android instance in the launcher
- `launcher-android-adb-port`: adb over the published port

**owner**

- `ci-owner-sleep-resume`: Sleep and resume with containers running
- `ci-owner-agent-workspace-menus`: agent-workspace menus on a real terminal
<!-- END GENERATED: ready-now -->

## Running

<!-- BEGIN GENERATED: running -->
**windows-ci**

- `engine-android-redroid`: Android apps via redroid

**owner**

- `release-v0112`: Release v0.11.2
<!-- END GENERATED: running -->

## Built, waiting

<!-- BEGIN GENERATED: built-waiting -->
_None._
<!-- END GENERATED: built-waiting -->

## Waiting on the owner

<!-- BEGIN GENERATED: waiting-on-owner -->
- `engine-gpu-decision`: GPU and devices in scope?
- `engine-egress-policy-decision`: Per-container network egress policy?
- `engine-systemd-decision`: Quadlet and systemd out of scope?
- `engine-teardown-cost-decision`: Cheaper container teardown: which option
<!-- END GENERATED: waiting-on-owner -->

## Timeline

<!-- BEGIN GENERATED: timeline -->
[The timeline](roadmap/timeline.md) shows every dated node as a bar from its start to its end.

Generated on 2027-01-01.
<!-- END GENERATED: timeline -->

## Done, by month

<!-- BEGIN GENERATED: done-by-month -->
<details><summary><b>Dec 2026</b>: 79 done</summary>

- `ci-clean-machine-hang-evidence`: Keep evidence of CI hangs (✔ done · unrated). When the clean-machine, isolation, upgrade or acceptance job fails, it uploads the standard user's engine folder (logs, bundle), also after a timeout kill, and clean-machine's engines write a goroutine dump after 300 s.
- `ci-cleanup-repo`: Clean up the whole repo (✔ done · unrated). A review-and-fix pass over all of podman-portable: bugs, checks that cannot fail, named pipes without buffers or with both sides writing first, PowerShell pitfalls (locale-dependent numbers, Windows PowerShell 5.1 gaps), duplicated script code; behavior unchanged apart from listed bug fixes.
- `ci-isolation-probes`: Isolation probes against Linux Podman (✔ done · unrated). A dispatch-only CI job checks what a container can reach and do (the engine API, other containers and networks, seccomp, capabilities, read-only roots, user namespaces, ulimits, junctions out of the share) against Podman on Linux, and every gap gets fixed.
- `ci-wl-chromium`: Headless Chromium (✔ done · unrated). Chromium from the playwright image renders a local page, runs JS (JIT) and takes a screenshot in all modes, with the default /dev/shm, and its user-namespace sandbox works as a non-root user.
- `ci-wl-compose`: Compose stack with healthchecks (✔ done · unrated). App, postgres and redis with service_healthy dependencies come up in about 11 s and come back with their data after an engine restart, once the engine runs healthchecks itself.
- `ci-wl-cpu`: AVX and AVX-512 code (✔ done · unrated). AVX2 and AVX-512 binaries and numpy/OpenBLAS give exact results under vector-clobbering signals in all three modes on an AVX host; CPUID is not virtualized, so rewrite-fxsave hides AVX only in /proc/cpuinfo.
- `ci-wl-mariadb`: MariaDB with direct and async I/O (✔ done · unrated). MariaDB runs with O_DIRECT on a volume; io_uring is missing (ENOSYS) so it uses libaio; mariadb-slap and restart durability pass.
- `ci-wl-node`: Node dev loop on a share (✔ done · unrated). npm ci of a real project on a shared folder works (symlinks, exec bits, about 15 s), and file watchers in the container see edits made from Windows within a second.
- `ci-wl-oom`: Containers out of memory (✔ done · unrated). The engine survives a container allocating 11 GB and keeps working, but --memory limits are accepted without being enforced.
- `ci-wl-soak`: Engine up for 90 minutes (✔ done · unrated). A 90-minute soak with periodic disk, network and HTTP work passes with no failed request and no memory climb (runsc.exe 0.3-0.5 GB); 20 minutes in the rewrite modes, where memory moved between 0.4 and 0.65 GB.
- `ci-wl-sqlite`: SQLite on a share, two writers (✔ done · unrated). WAL mode with two writers in separate containers works on the share; rollback-journal mode gets busy timeouts on host-backed storage, likely because a commit costs 15-19 ms there.
- `ci-wl-testcontainers`: Testcontainers from a Windows JVM (✔ done · unrated). A Maven test with Testcontainers starts postgres over the named pipe and runs SELECT 1, with Ryuk disabled; with Ryuk it fails, likely because the engine has no Docker socket for Ryuk to use.
- `ci-workload-agent-workspace`: agent-workspace on the docker shim (✔ done · mixed). lhns/agent-workspace (coding agents in containers) runs its Windows launcher, its compose file and its own tests against the launcher's docker, as a standard user, in a dispatch-only workflow; pi works, the other harnesses hit gvisor-windows gaps.
  - Linux leg of the workload, claude only, allowed to fail (2026-12-02)
- `ci-workloads`: Real-workload runs in CI (✔ done · unrated). A dispatch-only workflow runs real workloads, one job per workload and mode, as a fresh standard user against the single exe, and prints a workload x mode table; not a release gate.
- `engine-api-reachable-from-containers`: Containers reached the engine API (✔ fixed). Any container could control the engine through its unauthenticated API on TCP 8888; the API is now on a unix socket only, as on Linux, and a required check proves no container reaches it.
- `engine-compose-windows-bind-paths`: Compose binds of Windows paths (✔ fixed). docker compose sent C:\ bind paths to the engine untranslated, so every compose bind failed; the engine's machine marker is now hyperv, and Podman's API server maps them to /mnt/c/...
- `engine-container-process-isolation`: Containers cannot see each other (✔ done · unrated). A container cannot see or signal another container's processes or reach its IPC objects, as with Podman on Linux.
- `engine-healthcheck-scheduler`: Engine runs healthchecks itself (✔ done · unrated). The engine starts a small scheduler beside Podman that runs each container's healthcheck at its interval, because Podman needs systemd timers for that and the engine has none.
- `engine-linux-bind-non-root`: Linux non-root users cannot write binds (✔ fixed). On the Linux engine agent-workspace's launcher core, which runs as the host user's uid, cannot create a file in its bind mount ("Invalid argument"), so no harness launches.
- `engine-linux-owners`: Owners on Linux engine binds (✔ fixed). The rootless Linux engine kept no owner other than root on volumes and binds and a non-root user could not create files there; owners now persist in a hidden host xattr (runsc side in lhns/gvisor-windows sentry-linux-owner-xattr, ADR 0041).
- `engine-linux-postgres`: Postgres fails on the Linux engine (✔ fixed). On the Linux engine the postgres image exits at start; the entrypoint's chown and chmod get EPERM and initdb cannot access its data directory, with and without a volume.
- `engine-network-separation`: Separate container networks (✔ done · unrated). Containers on two different podman networks cannot reach each other, and the default bridge behaves as on Linux.
- `engine-no-docker-socket`: No Docker socket inside the engine (✔ fixed). Containers that mount the Docker socket (Testcontainers Ryuk, Traefik, Portainer) now find it at /var/run/docker.sock, and Testcontainers with Ryuk passes in all three modes; the API on TCP 8888 is also reachable from any container.
- `engine-replace-by-rename-cost`: Safe saves while a container reads (✔ done · unrated). A Windows replace by rename (an editor's safe save) onto a file a container reads every 0.5 s failed 20 times in 20 and never succeeded within 5 s; with reads every 2 s, 5 in 20 failed and waited up to 1.3 s; after the reader stopped it worked within 0.9 s.
- `engine-seccomp-and-capabilities`: Seccomp and capabilities as on Linux (✔ done · unrated). crun's default seccomp profile applies, --cap-drop really drops, the default capability set matches Docker's, and --read-only, no-new-privileges, --privileged, --user and user namespaces behave as on Linux.
- `engine-share-escape`: No escape out of the shared folder (✔ done · unrated). A container cannot leave the shared folder through a Windows junction or symlink, a .. path or a hard link that points outside it.
- `engine-share-non-root`: Share writable for non-root users (✔ fixed). Files Windows made in the share looked like root's 0644 files, so a container's non-root user could not write them; the share now shows them rwx for all, as Docker Desktop does.
- `engine-ulimits-and-disk-full`: ulimits and a full disk (✔ done · unrated). --ulimit nofile and nproc are enforced, and a container that fills the store or the share leaves the engine working.
- `launcher-autostart-keeps-share`: Auto-start keeps the share (✔ fixed). A podman or docker call that started a stopped engine started it without the share; start now records its share and the auto-start uses it.
- `engine-compose-stdin-eof`: Compose run ignores stdin EOF (✔ fixed). "echo hello \| docker compose run -T" prints hello and never ends, while "echo hello \| docker run -i" (the podman client) ends at EOF.
- `engine-disk-reserve`: Keep disk room for the engine (✔ done · unrated). When a container fills the disk it gets 'no space left' with 256 MiB still free, which only the engine may use, so Podman keeps answering (info, ps, create, run) and records exit codes; start --disk-reserve <MiB> changes it, 0 turns it off.
- `engine-harness-image-unpack`: Images with dangling symlinks fail (✔ fixed). Pulling agent-workspace's harness images fails with "lchown .../bin/claude: no such file or directory": chown -h of a dangling symlink fails on the storage folder (and is dropped on the share).
- `engine-linux-full-store-recovery`: Linux engine recovers from a full store (✔ fixed). On the Linux engine, after the store's volume is full the engine stops answering and does not recover after space is freed, while Podman on Linux recovers.
- `engine-memory-limit-not-enforced`: Resource limits not enforced (✔ fixed). Memory, CPU, process-count and I/O limits (--memory, --cpus, --pids-limit, block I/O) are accepted and ignored, because the engine runs with cgroups disabled.
- `engine-native-exec-enomem`: Programs linked at a low address fail (✔ fixed). The native claude (a 377 MB ELF) and cline (161 MB) binaries and the Python that uv downloads for hermes fail to execute with ENOMEM in a container, and opencode's install finds no working binary: they are non-PIE programs fixed at 0x200000 (the Python at 0x1ff000), below the engine's guest range, which starts at 0x400000 because Windows puts each stub process's PEB and TEB there (gvisor-windows results 3k).
- `engine-run-stdin-hang`: docker run -i sometimes never ended (✔ fixed). Acceptance step 8's docker run -i --rm alpine cat, with input from a file, printed it and then sometimes never ended (about 3 of 16 legs, all modes): the engine's unix socket forward in runsc lost the client's end of input. Fixed in gvisor-windows (results 3u).
- `engine-sqlite-rollback-lock`: SQLite rollback journal locks out writers (✔ fixed). With SQLite in its rollback-journal mode, a second writer on a volume or share got database is locked after its 10 s busy timeout. Windows Python on the same disk gets the same errors, so the cause is the host's flush cost, not the engine; a check keeps the engine's commit within 1.5x of Windows Python's.
- `release-next`: Release v0.6.0 (✔ done · successful). The next release carries the pinned gvisor-windows with the hang, fsync, idle-memory and re-placing work, the socket-only engine API and short handles on the share, once the apps pass and the speed limits hold in CI and on the dev VM.
- `ci-soak-with-limits`: Long run with limits set (✔ done · successful). The soak workload runs with memory and CPU limits set (90 minutes native, 20 minutes in the rewrite modes) to catch a slow charge leak.
- `engine-bind-outside-share`: Binds outside the share fail (✔ fixed). A bind mount of a Windows folder outside the share fails with "statfs /mnt/c/...: no such file or directory"; the launcher's podman and docker now add which folder is outside the share and how to share it.
- `engine-keyring-quota`: Execs failed after about 200 (✔ fixed). After about 200 container starts and execs in one engine's life, every further podman exec and podman run failed with "crun: join keyctl: Disk quota exceeded"; the engine no longer gives each container a session keyring.
- `engine-limits-linux-measured`: Limits measured on Linux (✔ done · mixed). The memory, CPU and process limits are checked on the Linux engine too (ci job limits-linux): memory, pids and cpuset as on Windows; --cpus undershoots its cap; the file cache is the host kernel's.
- `engine-linux-container-logs`: Container logs lost on Linux (✔ fixed). `podman logs` printed nothing for containers with the default log driver (Linux and Windows): the engine used journald and there is no journal.
- `engine-healthcheck-missed`: Healthcheck scheduler missed a container (✔ fixed). A container started with a healthcheck sometimes never had its check run and stayed starting, because the engine's event stream dropped its start; the engine now also looks for such containers every 5 s, at no measurable idle cost.
- `release-v070`: Release v0.7.0 (✔ done · successful). The next release carries isolation parity with Podman 6.2, enforced resource limits, the stub lockdown and programs linked at low addresses (Claude Code, opencode, uv's Python), once the merged head passes every gate, the speed check and the dev VM check.
- `ci-wl-hard-apps`: Harder apps as workloads (✔ done · unrated). Seventeen harder apps (JITs, databases, brokers, debuggers, a UPX-packed binary) run as workloads in the three Windows modes, on the Linux engine and on the runner's Docker as a control; 12 of 16 pass everywhere and their checks gate.
- `engine-appcontainer-default-evidence`: AppContainer stubs through podman-portable's gates (✔ done · unrated). Evidence for making AppContainer stubs (gvisor-windows ADR 0050) the default in the next release: podman-portable's own gates and a dev-VM run with WINSTUB_SANDBOX=appcontainer.
- `engine-store-recheck`: Re-check image store after outside changes (✔ fixed). A start re-checks the image store when image-layer folders changed from outside since the last check, and warns when the data folder is under Temp.
- `engine-dpkg-inuse-lib`: Replacing an in-use library panics (✔ fixed). apt upgrading a library that apt itself has mapped crashed the Windows engine and failed on the Linux engine; fixed (overlay copy-up of a mapped file, symlink size).
- `engine-podman-sqlite-wal`: Podman state DB in WAL mode (✔ done · unrated). Podman is rebuilt in the engine image with its state database in WAL mode and synchronous=NORMAL, so a podman run makes fewer disk flushes (33 before); CI measures the count and kills the engine mid-loop to check no created container is lost.
- `engine-win-lazy-text-missed-syscall`: Lazy patching misses UPX syscall (✔ fixed). On Windows the UPX tool from the UPX release (itself a UPX-packed static binary) was killed in a podman build step because lazy patching left one syscall unpatched; UPX support in the engine (gvisor-windows ADR 0053) fixed it.
- `engine-win-store-stale-tempdir`: Failed dpkg run wedges the store (✔ fixed). A failed dpkg run left a temp dir the engine could not remove, and every later Podman call failed; fixed (rename between hard links, ADR 0020).
- `launcher-linux-install-fresh-home`: Linux install before first start (✔ fixed). On Linux, podman-portable install as a fresh user's first command fails, because it writes its record into a folder only start creates.
- `ci-cli-surface-sweep`: Sweep untested Podman features (✔ done · unrated). A CI sweep ran every Podman feature we had never run against both engines and stock Podman; only UDP and host-IP ports, startup healthcheck status, /dev/fuse on Windows and restart after an engine restart differ.
- `engine-linux-pull-unpack-eperm`: Linux engine layer unpack EPERM (✔ fixed). Pulling the OpenSearch 2.19.8 image on the Linux engine failed while unpacking its base layer, which holds device nodes the store cannot keep; a Podman patch skips them as rootless Podman does, and the pull now works.
- `ci-proxy-repro`: Reproduce pulls behind a proxy (✔ done · successful). A CI job puts a proxy (and a TLS-inspecting CA) between the engine and a registry and shows that pulls fail today.
- `engine-proxy-ca-registry-config`: Proxy, CA and registry settings (✔ done · successful). Pulls work behind a corporate proxy or a TLS-inspecting gateway, and registry mirrors, insecure registries and extra CA certificates survive an engine restart.
- `engine-restart-policy-on-start`: Restart policies on engine start (✔ done · unrated). Containers started with --restart=always or unless-stopped come back after the engine restarts, as with podman-restart.service on Linux.
- `release-docs-refresh`: Refresh the isolation and workload docs (✔ done · unrated). The workloads and isolation pages say what the latest runs show, and the README lists the known differences.
- `release-v080`: Release v0.8.0 (✔ done · mixed). v0.8.0 ships AppContainer stubs by default, UPX support, the fxsave fix, host access times, forwarder auth, the 384 MB text cache, Podman's WAL database, the store re-check, stale temp dirs and device nodes on Linux, with two known issues listed in the release notes.
- `engine-cpu-cap-4-overshoot`: cpu-cap-4-0.5 overshoots to 0.55 (✔ fixed). With --cpus 0.5 and four busy processes a container sometimes gets 0.55 cores, just over the 10% tolerance of the oom workload's check.
- `engine-events-dropped`: Events dropped by podman events (✔ fixed). podman events sometimes misses container start events, so tools that follow events could miss state changes.
- `engine-linux-full-store-zero-free`: Full store blocks container removal (✔ fixed). On the Linux engine with the disk reserve off, a container that fills the store volume to exactly zero free bytes cannot be removed, so the space never comes back; the default reserve avoids it. Whether a run ends at exactly zero is fixed for a given build and flips within one block of starting free space.
- `engine-win-dotnet-rewrite-segv`: .NET crashes in rewrite modes (✔ fixed). The ASP.NET sample still crashes at start in the rewrite modes with W^X and tiered compilation off, so a second cause is there besides the double mapping.
- `engine-win-jit-double-map`: Double-mapped JIT code crashes (✔ fixed). Runtimes that map their JIT code twice from one shared memory object (one view writable, one executable) crash at start on Windows: .NET with W^X and Erlang's BEAM JIT; both run when the code is mapped once.
- `engine-cpu-stat-usage`: Container CPU usage is misreported under a CPU cap (✔ fixed). A container's CPU usage in cpu.stat (and so podman stats CPU %) is off under --cpus: on Windows about twice what it gets, on the Linux engine half with four busy processes; stock Linux is exact.
- `engine-linux-cpu-cap-undershoot`: Linux CPU caps undershoot (✔ fixed). On the Linux engine a container with --cpus gets 60 to 80 % of its cap (0.30 to 0.41 cores for 0.5); Windows is exact.
- `engine-startup-healthcheck`: Startup healthchecks mark the container unhealthy (✔ fixed). With --health-startup-cmd, a container whose startup check still fails shows unhealthy, where Podman shows starting and holds the regular check back until the startup check passes.
- `engine-win-device-fuse`: No fuse device on Windows (✔ done · unrated). podman run --device /dev/fuse fails on the Windows engine (stat /dev/fuse: no such file); the Linux engine and stock Podman pass the device through.
- `engine-win-ptrace`: ptrace does not work on Windows (✔ fixed). strace and gdb work in every Windows mode, as on the Linux engine: the engine keeps its syscall patches out of the debugger's way (gvisor-windows ADR 0060).
- `engine-zombie-conmon`: Zombie conmon in the engine (✔ fixed). Every container and exec left a dead process in the engine for its whole life, on Linux and Windows.
- `release-v090`: Release v0.9.0 (✔ done · mixed). v0.9.0 ships proxy and CA configuration, restart policies after an engine restart, per-container keyrings, catatonit as pid 1, .NET, RabbitMQ, gdb and strace on Windows, the native %fs fix, CPU charging by host time and faster large-program starts; known issues: a freeze under heavy exec load (also in v0.8.0), a rare exec that never returns, ClickHouse's ptrace workaround.
- `ci-cleanstorm-gate`: cleanstorm is a regular gate (✔ done · unrated). The exec-burst workload cleanstorm (200, 400, 700 execs whose cleanups fire together) runs in the all set: no-livelock gates in every round; no-wedge, no-starvation and no-engine-death (no engine panic or fatal error) gate rounds 200 and 400; round 700 is info (host commit limit).
- `ci-netloop-gate`: netloop is a regular gate (✔ done · unrated). The workload netloop (150 cycles of network create, run --network, network rm) runs in the all set: every cycle must succeed and the engine's interface, link, address and route counts must end where they started.
- `ci-fs-census`: Weekly %fs census (✔ done · unrated). Once a week (fs-census.yml) the all and hard sets run in rewrite mode with the census switch on, so every unrewritten %fs instruction that runs traps; one whose bare address is mapped, or a missed site, fails the run.
- `release-v0100`: Release v0.10.0 (✔ done · mixed). v0.10.0 fixes v0.9.0's freeze under heavy exec load, costs less host memory per engine process, fails only the guest when host commit runs out and patches large programs faster; known issues: the engine can stay stuck at the host-commit edge, commit exhaustion, unrewritten %fs sites, compose output cut, a rare exec that never returns, ClickHouse's ptrace workaround.
- `release-v0110`: Release v0.11.0 (✔ done · mixed). v0.11.0 keeps the engine alive when its own containers use up the host's commit, proves which %fs accesses are safe after a lost base, fixes network create failing after about 70 network cycles and keeps the API forwarder accepting; known issues: the engine can still stay stuck at about 700 busy execs, slower healthchecks on the owner's fxsave PC, a rare exec that never returns, ClickHouse's self-check.
- `engine-win-healthcheck-slower-fxsave`: Slower healthchecks on the owner's PC (✔ fixed). On the owner's PC in fxsave mode the app check's healthcheck step takes 87 s with v0.11.0 against 52 s with v0.10.0, and a postgres container restart 53 s against 18 s; CI does not show it.
- `release-v0111`: Release v0.11.1 (✔ done · mixed). v0.11.1 is a hotfix of v0.11.0: the engine no longer stalls when about 700 execs end at once (the debugger loops no longer poll), and the engine no longer crashes on a socket dial while shutting down.

</details>

<details><summary><b>Nov 2026</b>: 13 done</summary>

- `ci-linux-distro-matrix`: Linux distributions tested (✔ done · unrated). CI runs the Linux launcher on Ubuntu 22.04, 24.04 and 26.04 and on Fedora with SELinux enforcing in a VM, and measures API latency.
  - Fedora VM falls back to software emulation (2026-11-28)
  - Fix fedora summary step (2026-11-28)
  - README: tested Linux distributions (2026-11-28)
- `engine-runsc-pinned`: runsc pinned from gvisor-windows (✔ done · unrated). The runsc inside the bundle is built from one gvisor-windows commit named in GVISOR_WINDOWS_REF; the dependency is one way, and that repo never refers back.
  - Bump gvisor-windows pin, Linux NAT fixes (2026-11-28)
  - Bump gvisor-windows pin, listener priming (2026-11-28)
- `engine-short-names-need-tty`: Short image names need a prompt (✔ fixed). podman-portable docker run postgres fails with "short-name resolution enforced but cannot prompt without a TTY": the engine is a service, and only names in the image alias file resolve.
- `launcher-embedded-clients`: Podman and docker clients inside (✔ done · unrated). The stock Podman client and docker compose are embedded, and the exe acts as podman or docker when started under that name, so no separate client or connection setup is needed.
  - docker is Podman's docker-compatible name, no Docker CLI embedded (2026-11-28)
- `launcher-linux`: Linux launcher on rootless runsc (✔ done · unrated). The same launcher source builds a Linux binary that runs the engine in a rootless runsc, with a supervisor that relays client connections into the sandbox.
  - The API is no longer on a host TCP port (2026-11-28)
  - One dead-end boot publish before the seccomp filter (2026-11-28)
- `launcher-pipe-name-per-user`: Engine pipe name per user (✔ fixed). Windows named pipes are machine-wide, so a second user found the first user's engine pipe and refused to start; the pipe name now carries the user.
  - Two-user isolation tests, Windows and Linux (2026-11-28)
- `launcher-single-exe`: One exe, one engine per user (✔ done · unrated). One download that unpacks runsc and the Podman engine image on first start and runs a single engine per user, guarded by a mutex, a state file and the pipe name.
  - Skeleton, pinned runsc build, engine image, packing (2026-11-28)
  - Single-engine launcher, zip with launcher (2026-11-28)
  - Socket URL that works from any drive (2026-11-28)
  - Clean-machine and acceptance jobs, release workflow (2026-11-28)
- `release-asset-names`: Release files without versions (✔ done · n/a). A release has one file per platform with no version in its name, plus SHA256SUMS, NOTICE, LICENSE and the README; it stays a pre-release.
  - Stable release asset names beside the versioned ones (2026-11-28)
- `ci-app-check`: App check in CI (✔ done · unrated). CI fails when Java, postgres (restart, published port from the host) or nginx break, in every Windows mode and on Linux.
- `ci-own-tech-tree`: This repo keeps its own tree (✔ done · n/a). A node lives in the repo where its commits land; the check runs in this repo's CI.
- `launcher-easy-upgrades`: Easy upgrades (✔ done · unrated). A newer exe replaces the running engine of an older version with one command, keeping images, containers, volumes and the shared folder, and refreshes the installed podman and docker.
- `launcher-first-run-unpack`: Smaller first-run unpack (✔ done · unrated). The podman-portable binary unpacked about 830 MB on the first start of each version and never removed old version folders; the engine root is now an allowlist from the same pinned image, and old versions are removed.
  - Old version folders removed at every engine start (2026-11-29)
  - Unpack notice only when unpacking, once per version, with the elapsed time (2026-11-29)
  - Cold pull guard, smoke tests (run --init, pod, save and load) and the arm64 probe in CI (2026-11-29)
- `ci-gaps`: CI gaps closed (✔ done · unrated). Every push runs native, rewrite and rewrite-fxsave; the app check sends a real SELECT 1 over the published port and checks that the data and the port survive an engine restart.

</details>
<!-- END GENERATED: done-by-month -->

## Tracks

<!-- BEGIN GENERATED: tracks -->
Each track has its own page with its tree, node table and per-node details.

- [launcher - launcher](roadmap/tracks/launcher.md): 14 nodes (8 done, 5 next, 1 blocked)
- [engine - engine](roadmap/tracks/engine.md): 65 nodes (50 done, 1 in progress, 14 next)
- [release - release](roadmap/tracks/release.md): 10 nodes (9 done, 1 in progress)
- [ci - ci](roadmap/tracks/ci.md): 28 nodes (25 done, 3 next)
<!-- END GENERATED: tracks -->
