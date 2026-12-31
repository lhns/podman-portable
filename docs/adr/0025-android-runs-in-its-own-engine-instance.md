# 0025. Android runs in its own engine instance

- Status: Accepted (owner, 2026-12-30); partly supersedes ADR 0001 "one sandbox per user, always"
- Date: 2026-12-29

## Context
- Android (redroid 15) needs the runsc flags `--binder`, `--ebpf` and `--kernel-release=6.6.0` (gvisor-windows ADRs 0077, 0079; both say "podman-portable's `android` engine option sets it"). Runsc flags are per sandbox: one Sentry, one kernel for every container in it. All of a user's containers share one sandbox (ADR 0001).
- What each flag changes for a container that does not use Android, if set on the shared engine:
  - `--kernel-release=6.6.0`: `uname -r` and `/proc/sys/kernel/osrelease` say 6.6.0 instead of 4.19.0 for every container; software that picks code paths by kernel version can change behaviour.
  - `--ebpf`: `bpf(2)`, bpffs and the hooks exist sandbox-wide. `kernel.unprivileged_bpf_disabled` is one value per sandbox (gw ADR 0079: default 2); Android's netbpfload writes 0, so with Android up, unprivileged MAP_CREATE/PROG_LOAD opens for every container. netd's 14 cgroup programs attach on its cgroup root; cost per hook site is one atomic load with nothing attached, and the cost with Android's programs attached is not measured for the other containers of that Sentry.
  - `--binder`: registers the binderfs type and devices only (a mount needs CAP_SYS_ADMIN); no visible change for other containers.
  - Beyond flags: Android's memory and its crashes and OOMs would share the sandbox with the user's other containers.
- The launcher already derives everything per engine from one name, but has no per-instance mechanism: `instanceName = "default"` is a constant (`cmd/podman-portable/main.go`; ADR 0001 kept it so "a flag could return later"); the pipe `podman-<user>-<name>`, data folder `instances/<name>`, sandbox id `podman-portable-<name>` and connection name derive from it. Runsc flags are global: `runscFlags()` (Linux) / `runscArgs()` (Windows) plus `RUNSC_EXTRA_FLAGS` from the start's environment. Every caller uses `newInstance(home)`, i.e. `default` (start, stop, status, the podman/docker wrappers in `client.go`, uninstall, payload cleanup, upgrade).
- Not per instance today: the Linux socket `$XDG_RUNTIME_DIR/podman-portable/podman.sock` (`socketPath` ignores the name); `uninstall`'s and the payload cleanup's "engine running" check (default only). The Windows start mutex is per user; it only serializes starts, so it can stay shared.
- Nested boot (topology probe, pp branch `probe-android-topology`): redroid boots as a Podman container (crun, netavark) inside the engine once the device nodes below exist (rerun 52628493683). Networking on the default netavark bridge works: Android gets its Ethernet default network, netd's policy rules and per-network tables apply, and all 6 network verify checks pass (pp 52740409361; the earlier "no default network" was the probe sampling before the network came up). `--network host` crashed the engine through a Sentry double-NAT panic (gw ADR 0087, fixed separately), so the instance uses the bridge. Open: adb over the published port (127.0.0.1:5555) accepts TCP but the adb session stays offline, so scrcpy gets no frames; it is a port-forward path problem to fix before release.

## Decision
- **`podman-portable android start|stop|status`** runs Android in a second, fixed instance named `android`: own sandbox (`podman-portable-android`), pipe, socket, data folder (`instances/android`: storage, logs, config) and Podman API. The default engine never gets the Android flags.
- **Instance flags are a fixed table in the launcher**, keyed by instance name: `android` adds `--binder --ebpf --kernel-release=6.6.0` to the usual engine flags (which already hold `--in-sandbox-cgroup=v2 --net-raw --allow-suid`). No user-named instances and no free-form flags; `RUNSC_EXTRA_FLAGS` stays the diagnosis hook. The table is code, so a restart or upgrade derives the flags from the name again (Linux's put-back keeps using the `serve.json` copy, as now).
- **The instance also has its own engine spec devices.** The topology probe (pp run 52602385479) died 6 s into boot nested: apexd-bootstrap found no `/dev/mapper/control` (the engine spec lists only null, zero, full, random, urandom, tty; crun `--privileged` can pass through only what the sandbox's `/dev` has). With `/dev/mapper/control` and `/dev/loop0`..`loop63` created in the sandbox, redroid boots nested in 38 s and the Settings and restart gates pass (rerun 52628493683). The `android` entry of the table therefore also adds these device nodes to the engine spec; the default engine keeps them out.
- **`android start` also runs the pinned redroid image** in that instance (`--privileged`, the build.prop override on Windows, adb/scrcpy ports published on localhost); `android stop` stops the instance. `android status` prints its connection (`podman-portable-android`) for users who manage it with podman/docker directly. The installed `podman`/`docker` wrappers keep talking to `default`.
- **Made per instance:** the Linux socket path (`$XDG_RUNTIME_DIR/podman-portable/<name>/podman.sock`); `uninstall` and payload cleanup check every instance; `upgrade` and `status` cover each running instance.

## Consequences
- Containers in the default engine behave as without Android; Android's flags, cost and failures stay in its own sandbox.
- Android and the user's containers share no networks, volumes or images; they meet only over host ports. The redroid image lives in the android instance's store only.
- Two Sentries run while Android is up (the engine alone holds about 790 MB before the container; the redroid image is 1.67 GB in the android store).
- The "one engine per user" guards (state file, pipe check) become per instance.
- Rejected: Android flags on the default engine (changes every container, above); flags per container (impossible: one kernel per sandbox); user-named instances with free flags (no requirement asks for it).

## Owner answers (2026-12-30)
- CLI: `podman-portable android start|stop|status`; `android start` also runs the pinned redroid.
- No `--share` for the android instance.
- Windows and Linux ship together (no Linux-first release); the build may start on Linux.
- Before release: adb over the published port (the session stays offline in the topology probe), and two windows-nat engines of one user side by side (host-port and DNS clashes) examined.
