# Harder apps

Verdict: 12 of the 16 apps (the out-of-scope probes aside) pass in all three Windows modes, 14 with the fix of gvisor-windows ADR 0059 (next release). Their checks that passed in two runs now gate. The real failures on Windows:
- .NET and RabbitMQ crashed at start: their JIT code is double-mapped, and .NET's assemblies are PE files whose metadata was patched. Fixed by gvisor-windows ADR 0059 (branch jit-double-map, run 49373810013); see below.
- ptrace did not work: strace and gdb failed with `EIO`. Fixed by gvisor-windows ADR 0060 (pinned 265c48df72, run 49660273388); see below.
- dpkg replacing an in-use library crashed the Sentry (round 2) or failed and then wedged the store, so the engine answered no more calls (round 3).
- The `upx` tool from the UPX release, itself a UPX-packed binary, was killed at start in a `podman build` step on the pins of rounds 3 and 4 (lazy patching left a syscall unpatched: tripwire; the old pin segfaulted). With UPX support in gvisor-windows (ADR 0053, pinned) the goupx build, pack and run pass in all three modes (run 48096271154).
- ClickHouse's server takes 2 to 5 minutes to start, against 3 s on the Linux engine.

The Linux engine passes everything except dpkg's backup hard link inside a `podman build` step (ENODEV; the same upgrade passes in `podman run`). The OpenSearch pull, which failed on a layer with device nodes, passes with the Podman patch of ADR 0021 (merged 2026-12-10).

Docker-in-docker and systemd were probed as out of scope.

These are the `hard` workloads of `.github/workflows/workloads.yml` (dispatch with `workloads=hard`; not in `all`). There is one script per app in `ci/workloads/<app>/`, with the images pinned by tag and digest.

A check is info until it is listed in its script's `$Gated` (helper `Result` in `ci/workloads/run.ps1`); the table job shows info checks that would fail as "info fail". Modes:
- `linux`: podman-portable's Linux engine, as a fresh user, with the exe of a ci run (`linux_exe_run`).
- `stock`: the Linux runner's own Docker, the control. A failure there means the script is wrong.

Pins:
- Windows: gvisor-windows a2a7864692.
- Linux engine: the exe of ci run 47810667627, from gvisor-windows f9723f2bc4.
- Control run 47952446925 reran the Windows failures with the f9723f2bc4 exe. Every result was the same, so none is new with the bump.

Runs:
- 47944546673 (round 1): Linux engine jobs void (launcher defect below), several script bugs.
- 47952441481 (round 2).
- 47952446925 (old-pin control).
- 47964809096 (round 3: goupx without apt plus its repro checks, search, openresty with gating on).
- 48017948827 and 48017954696 (round 4: goupx with one build step per program, on the new pin and on the old pin).
- 48096271154 (goupx on the pin with ADR 0053: build, pack and run pass in all three modes).

## Results (round 2)

| app | native | rewrite | rewrite-fxsave | linux | stock |
|---|---|---|---|---|---|
| openresty (LuaJIT handler) | pass | pass | pass | pass | pass |
| php (fpm + nginx, opcache JIT; WordPress + MariaDB compose) | pass | pass | pass | pass | pass |
| dotnet (ASP.NET sample, `dotnet --info`) | **SIGSEGV at start**; runs with W^X off. ADR 0059: pass | **SIGSEGV**, also with W^X off. ADR 0059: pass | **SIGSEGV**, also with W^X off. ADR 0059: pass | pass | pass |
| rabbitmq (3.13 management, publish/get) | **crash at start**; runs with `+JMsingle true`. ADR 0059: pass | same | same | pass | pass |
| bun (server, CPU loop) | pass | pass | pass | pass | pass |
| deno (server, CPU loop) | pass | pass | pass | pass | pass |
| search (OpenSearch 2.19 single node) | pass | pass | pass | **pull fails** (layer unpack EPERM); passes with ADR 0021's patch | pass |
| mongodb 8.0 | pass | pass | pass | pass | pass |
| clickhouse 24.8 | pass, server start 128 s | pass, 197 s | pass, 296 s | pass, 3 s | pass, 2 s |
| kafka 3.9 (KRaft) | pass | pass | pass | pass | pass |
| etcd 3.5 | pass | pass | pass | pass | pass |
| monitoring (Prometheus self-scrape, Grafana health) | pass | pass | pass | pass | pass |
| ruby (Sinatra, YJIT) | pass | pass | pass | pass | pass |
| debuggers (strace, gdb) | **ptrace fails** (apt pass). ADR 0060: pass | same | same | pass | pass |
| firefox (Playwright image, JS-painted pixel) | pass | pass | pass | pass | pass |
| goupx (Go + UPX built with `podman build`) | round 2 **Sentry panic** in apt; rounds 3 and 4 (no apt) **upx (UPX-packed) killed: tripwire on an unpatched syscall** (old pin: SIGSEGV), and the apt repro wedges the store; with ADR 0053 (run 48096271154) build, pack and run **pass** | same | same | round 2 **dpkg ENODEV** in the build; round 3 pass | pass |
| outofscope: dind | dockerd up; a container fails (BPF_PROG_ATTACH) | same | same | same | ok |
| outofscope: systemd as PID 1 | running (with and without --privileged) | same | same | same | exits 255 (runner cgroups) |

Gating since round 2: every check of openresty, php, deno, kafka, mongodb (8.0), monitoring, ruby, search and firefox, plus:
- `bun-serve`, `bun-cpu-loop`;
- etcd `put-get`, `wal-fsync`, `clean-stop`;
- `dotnet-info`;
- `debuggers-apt`; since ADR 0060 also `debuggers-strace`, `debuggers-strace-f`, `debuggers-gdb-run`, `debuggers-gdb-breakpoint`, `debuggers-gdb-step`.

They passed in all three Windows modes in rounds 1 and 2 with unchanged checks.

## Failures

- **.NET: SIGSEGV at start on Windows (exit 139, no output). Fixed: gvisor-windows ADR 0059 (branch jit-double-map).**
  - Cause 1, all modes (red 49357140568, debug log): the runtime maps a memfd (`doublemapper`) twice, `MAP_SHARED`. The engine ran the read-execute view as a private patched copy taken at the first fetch, so code the JIT wrote later through the read-write view never ran: the fault is a write at `rip == rax`, the stub executing `00 00` while the shared memory held code. Now a shared executable mapping runs unpatched, as the shared memory itself (as writable and executable memory, ADR 0031).
  - Cause 2, rewrite modes (W^X off): a .NET assembly is a PE file whose executable section holds metadata next to its precompiled code. Nothing told code from data, so the whole mapping was patched, %fs look-alikes in the metadata included, and libcoreclr read a pointer past the dll's mapping. Now a file that is not ELF is patched by the flow of the code (ADR 0051). With only this fix (49360606378) W^X off passes in all three modes.
  - Green: workloads 49360965571 and hard 49373810013 (exe of ci 49360957436). First HTTP 200: 5.3 to 7.3 s native, 4.8 to 5.2 s rewrite, 5.3 to 7.3 s rewrite-fxsave, 2.6 s on the Linux engine. `dotnet-aspnet-home` and `dotnet-clean-stop` gate.
  - Earlier diagnosis:
    - Modes: all three Windows modes. The Linux engine and stock pass, so the cause is in the Windows port.
    - Natively, `DOTNET_EnableWriteXorExecute=0` makes it pass. W^X maps the JIT's code pages twice from one shared memory object, one view writable and one executable, so the native failure is the double mapping.
    - In the rewrite modes it still crashes with W^X off, and with tiered compilation off too. There is a second cause there, likely JIT-written code meeting the syscall patching. Not confirmed.
    - `dotnet --info` passes everywhere, but in this runtime-only image it runs no managed code.
    - Repro: `podman run --rm -p 8080:8080 mcr.microsoft.com/dotnet/samples:aspnetapp` exits 139; add `-e DOTNET_EnableWriteXorExecute=0` (native mode) and it serves.
- **RabbitMQ (BEAM JIT): crash at start on Windows. Fixed by the same change (double mapping): broker, round trip and stop pass in all three modes without `+JMsingle` (49360965571, 49373810013) and now gate.**
  - Modes: all three Windows modes. Native and rewrite-fxsave exit 1 (`function_clause` in `erl_init:start`, a crash dump); rewrite exits 139.
  - The Linux engine and stock pass.
  - `RABBITMQ_SERVER_ADDITIONAL_ERL_ARGS=+JMsingle true` (JIT code single-mapped) passes in all three modes, with the publish/get round trip. Same cause as .NET's native failure: double-mapped executable memory.
  - Round 1's stock failure was a script race (a root `rabbitmq-diagnostics` call wrote `.erlang.cookie` before the server did), fixed.
- **ptrace on Windows: strace and gdb failed. Fixed: gvisor-windows ADR 0060 (pinned 265c48df72; on the pin, run 49660273388).**
  - Cause: the platform refused to prepare an address space for ptrace (its patched syscalls cannot be undone), so PTRACE_TRACEME, ATTACH and SEIZE returned `EIO` (red 49499802830 on pin 2d121eaf50).
  - Fix: the patches stay; a tracer's writes to code reach the copy that runs, an int3 stops after the int3 as on Linux, and a single step stops at the next guest instruction.
  - Green 49502458666: `strace -f` (also across a fork and an exec), gdb run, `break write`, `print $rdi`, `bt`, three `stepi`, `finish` and `continue` run to a normal exit in all three modes, as on the Linux engine and stock. (That run's step check counted a `finish` message batch gdb does not print, and failed on stock too; it now counts the `stepi` stops: run 49505499912.) The strace and gdb checks gate.
  - Not like Linux: a step onto a patched syscall site runs the whole patch (the `mov` and the syscall); hardware watchpoints do not work (gVisor ignores the debug registers, on the Linux engine too).
  - Exact old error: `strace -f true` exited 1 after one trace line; gdb said `ptrace: Input/output error` and its program exited 127. The container has `--cap-add SYS_PTRACE --security-opt seccomp=unconfined`.
- **dpkg replacing an in-use library.**
  - Trigger: `apt-get install xz-utils` in `golang:1.23.12-bookworm` upgrades liblzma5, which apt and dpkg have mapped.
  - Linux engine: dpkg fails with "unable to make backup link of './lib/x86_64-linux-gnu/liblzma.so.5.4.1' before installing new version: No such device", that is ENODEV from link().
  - Windows, all modes, both pins: the Sentry panics (nil `lisafs.ClientFD` in `gofer.handleReadWriter.Read`, under a page fault of a file mapping: `HandleUserFault` → `gofer.dentry.Translate`). The API connection drops and the build fails. The launcher starts a new engine on the next call.
  - Stock Docker passes.
  - The goupx build now unpacks UPX without apt. Its `goupx-repro-*` checks run the hard link and the upgrade in `podman run` (round 3, run 47964809096):
    - On the Linux engine both pass, so the ENODEV is specific to the build container.
    - On Windows (all modes), hard links to lower-layer files work, and the upgrade fails in dpkg (exit 100) without a panic this time.
    - After that, every API call fails with "overlay: recover stale temp dirs: error removing stale temp dir: unlinkat .../diff/usr/lib/x86_64-linux-gnu: directory not empty", and `podman info` exits 125. The engine is unusable; Podman retries this recovery at each store open.
  - Round 5 (branch store-wedge; workloads 48359705954, before the fixes) found the causes. Three are in gvisor-windows and one is in Podman:
    - The overlay copied up a mapped file into an upper file it had opened write-only, then moved the mappings to it.
      - Linux: a gofer file opened write-only has no host FD to map, which gives ENODEV.
      - Windows: the next page fault read through a missing handle and panicked the Sentry.
      - `mapped-replace.sh` maps the lower-layer liblzma, then does dpkg's link, rename-over and unlink. It fails this way in `podman run` and in a build step alike.
      - The old repro passed in `podman run` because its first `ln` copied the file up before apt mapped it.
    - On Windows a native symlink's lstat size was 0, so dpkg stopped with "symbolic link '/lib/x86_64-linux-gnu/liblzma.so.5' size has changed from 0 to 2" and rolled back.
    - The rollback renames each `*.dpkg-tmp` backup link over the name it was linked from. rename(2) between two links of one file does nothing, but the Sentry still moved its dentry, so the backup names disappeared from the engine's listings while the host kept them.
      - The host listing in `wedge-apt-upgrade.txt` shows only `*.dpkg-tmp` files left. They open and delete fine from the host.
      - Removing the layer therefore failed with "directory not empty".
    - c/storage's `RecoverStaleDirs` then failed every later store open with that error. With the engine stopped, the test plants a stale temp dir with one file held open and one delete-pending; the engine then did not start at all.
  - Fixes:
    - gvisor-windows branch store-wedge: copy-up opens the upper file read-write when the file has mappings; rename between hard links of one file is a no-op in the gofer and the overlay; a native symlink's size is its target's length; a read without a handle returns EIO instead of panicking.
    - Podman patch `engine/podman-stale-tempdirs.patch` (ADR 0020): a stale temp dir that cannot be removed is moved aside or left in place, with a warning, and the store opens anyway.
- **Lazy patching missed a syscall in a build step (Windows, all modes). Fixed: gvisor-windows ADR 0053 (UPX support, pinned); goupx build, pack and run pass in all three modes in run 48096271154.**
  - In round 3 the step `go build && upx --best --lzma && upx -t && ./hello` exited 137.
  - The engine log says "5 candidates for an unreached syscall in lazy file text", then "TRIPWIRE: the kernel returned to 0x5feae6 in guest text, after a syscall instruction that was not patched".
  - This is the ADR 0051 mechanism of gvisor-windows a2a7864692. The Linux engine and stock pass.
  - Round 4 ran one build step per program:
    - go build passes, and so does running the unpacked Go program.
    - The step that dies is `upx --best --lzma hello`, that is `/usr/local/bin/upx` from `upx-4.2.4-amd64_linux.tar.xz`. UPX's release binaries are UPX-packed themselves, so the packed program at fault is upx, not the packed hello (which never ran).
  - The engine log lists 5 candidates but only 4 breakpoint addresses: `[0x88dccb 0x88dcd3 0x88d293 0x88deae]`. x86 has 4 debug registers, which would leave the fifth candidate without one.
  - The tripwire fires at 0x5feae6. The bytes before it end in `0f 05 | 5a c3`, so the unpatched instruction is the `syscall` at 0x5feae4, followed by `pop rdx; ret`. That address is not among the four listed.
  - Exit 137 in all three modes.
  - The old pin (f9723f2bc4) fails the same step with exit 139 (SIGSEGV) and no tripwire, which is the UPX failure from before ADR 0051. So the new pin turns a segfault into a tripwire kill; it is not a regression.
  - Round 4 also reproduced the wedged store after the apt repro on both pins.
- **ClickHouse server start is very slow on Windows.**
  - `SELECT 1` answers after 128 to 296 s, against 3 s on the Linux engine and 2 s on stock; the old pin is similar (187 to 262 s).
  - `clickhouse local` (no server) takes 8 to 16 s, against 1 to 5 s.
  - Round 1's rewrite-mode failures were this slowness against a 180 s deadline (now 300 s).
  - Cause open. The server starts many thread pools and maps large regions, both of which cost more on Windows.
- **OpenSearch pull on the Linux engine.** Unpacking a layer fails with "operation not permitted", in rounds 2 and 3, so it is deterministic. Windows and stock pull it.
  - Cause: the Amazon Linux base layer holds char devices (`dev/null`, `dev/zero`, `dev/console`, ...). gVisor's directfs `mknod` on the store's gofer mount creates only regular files and whiteouts and returns EPERM for them, and Podman in the sandbox sees no user namespace, so c/storage does not skip them as stock rootless Podman does.
  - Fix (ADR 0021, Accepted 2026-12-10): `engine/podman-device-nodes.patch` skips a device node whose creation fails with EPERM. `ci/linux-test.sh` imports a tar with `/dev/null`: red ci 48425915337, green ci 48426057549; workloads search linux and native pass, 48429610863.
- **Launcher: `install` as the first command fails on Linux.**
  - Error: "open ~/.local/share/podman-portable/installed.json: no such file or directory".
  - Cause: `cmdInstall` writes into the home folder that only `start` creates. `ci/linux-test.sh` starts first, so CI missed it.
  - Fixed: `cmdInstall` now creates the home folder before writing; the workaround in `run.ps1` is gone, so the Linux workload legs prove the fix.

## Readings

- JITs that work in every mode: LuaJIT (`jit=true`), PHP opcache JIT, Ruby YJIT, V8 (deno), JavaScriptCore (bun), the JVM (Kafka, OpenSearch), Go, Firefox's SpiderMonkey, and the BEAM JIT with `+JMsingle`.
- CPU loops on Windows are within 0.9x to 1.4x of stock (bun 332 to 475 ms against 336; deno 399 to 420 against 316).
- MongoDB 8.0 needs AVX and starts in all modes, rewrite-fxsave included. That mode hides AVX in `/proc/cpuinfo` only, and MongoDB checks CPUID. The 4.4 fallback was not needed.
- OpenSearch single node:
  - `/proc/sys/vm/max_map_count` reads 2147483647 in the sandbox (1048576 on stock).
  - The log has no bootstrap-check or max_map_count line, since single-node discovery does not enforce the checks.
- etcd:
  - WAL fsync mean: 3.6 to 5.6 ms on Windows, 1.0 ms on the Linux engine, 2.3 ms on stock.
  - `etcdctl check perf` (s load) fails on Windows on its 0.5 s slowest-request bound (0.8 to 1.5 s); throughput is 150 writes/s everywhere. This is the host's flush cost, recorded as a reading.
- Signals: bun as PID 1 without a SIGTERM handler ignored `podman stop` on stock, which is normal Linux, but stopped at once on gVisor (both engines). The app now handles SIGTERM.
- Out of scope:
  - Docker-in-docker: dockerd starts in the sandbox, but its containers fail on `BPF_PROG_ATTACH` (cgroup device eBPF).
  - systemd as PID 1 reaches `running` in every gVisor mode.
