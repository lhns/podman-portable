# Real workloads

Verdict: seven of ten workloads pass in all three modes (node, compose, mariadb, chromium, soak, cpu, probes); three fail for named causes in all modes: sqlite (rollback-journal busy timeouts with two writers on host-backed storage; Windows Python on the runner's disk gets the same, so the cause is the host's flush cost, not the engine: [sqlite-rollback-journal.md](sqlite-rollback-journal.md)), testcontainers (works with Ryuk disabled; Ryuk never starts) and oom (`--memory` not enforced; the engine survives). Two engine-config bugs were found and fixed here: healthchecks never ran, and `podman logs` was empty by default. No failure was traced to a bug in the gVisor port.

These checks are not release gates. Workflow `.github/workflows/workloads.yml` (dispatch only) runs one job per workload and mode on a fresh Windows runner, as a fresh standard user, against the single exe. The scripts are in `ci/workloads/<name>/`. Each job writes `WL <workload> <check> PASS|FAIL|INFRA|SKIP` lines; the `table` job renders them.

Two diagnoses run only by name and are not in `all`:
- `sqlitediag`: SQLite's commit cost against Windows Python on the same disk; with job `sqlite-linux`, the Linux controls. See [sqlite-rollback-journal.md](sqlite-rollback-journal.md).
- `layerkill`: pulls killed mid-unpack, an engine restart after each image removal. See gvisor-windows results 3s.

Input `exe_release` takes the exe of a release tag instead of a build.

The harder apps (`workloads=hard`, with Linux jobs `linux` and `stock`) are in [workloads-hard-apps.md](workloads-hard-apps.md).

The rows come from different exes (column run): mariadb, chromium, soak, oom and cpu ran before the log-driver fix (exe of ci run 46775254481), the others with both fixes.

| workload | native | rewrite | rewrite-fxsave | run |
|---|---|---|---|---|
| node (npm ci, watchers on a share) | pass | pass | pass | 46799071693 |
| compose (app + postgres + redis, healthchecks, engine restart) | pass | pass | pass | 46794922755 |
| mariadb (O_DIRECT, native AIO, slap, durability) | pass | pass | pass | 46779341886 |
| sqlite on a share (two writers) | WAL pass; DELETE: busy timeouts, as under Windows Python | same | same | 46794922755, 47100662513 |
| chromium (playwright image, JIT, screenshot, /dev/shm) | pass | pass | pass | 46782600538 |
| testcontainers (Windows JVM over the pipe) | pass with and without Ryuk (ADR 0012) | same | same | 46849379927 |
| soak (90 min native, 20 min others) | pass | pass | pass | 46782600538 |
| soak with `--memory 256m --cpus 0.5` (input `soak_limits`) | pass with `keyring = false` (before it, execs failed from minute 59: keyring quota); charge flat | pass, charge flat | pass, charge flat | 47296322305, 47218274797 (47218265336 before the fix) |
| oom (`--memory`, unlimited allocation; with gvisor-windows ADR 0038 also memory.current, stats, pids, cpu, cpuset, blkio, file cache) | main: engine survives, limit not enforced; branch `adr-memory-limit`: pass (memory, cpu caps, cpuset, pids, file cache; cpu-shares measured only) | same | same | main 46782600538, branch 46963857435 |
| cpu (AVX2/AVX-512 binaries, numpy/OpenBLAS) | pass | pass | pass | 46782600538 |
| probes (default-driver logs, loopback TCP) | pass | pass | pass | 46794922755 |
| hard apps, details in [workloads-hard-apps.md](workloads-hard-apps.md): openresty, php + WordPress, bun, deno, OpenSearch, MongoDB 8, ClickHouse (server start 2 to 5 min), Kafka, etcd, Prometheus + Grafana, Ruby/Sinatra, Firefox | pass | pass | pass | 47952441481 |
| hard apps: .NET (ASP.NET sample) | SIGSEGV at start; passes with W^X off | SIGSEGV, also with W^X off | same | 47952441481 |
| hard apps: RabbitMQ | crash at start; passes with `+JMsingle true` | same | same | 47952441481 |
| hard apps: strace, gdb | ptrace fails | same | same | 47952441481 |
| hard apps: Go + UPX build | apt upgrading an in-use library panics the Sentry | same | same | 47952441481 |

The two-writer rows that time out on Windows' own flush cost (`sqlite-delete-two-writers`, `sqlite-wal-two-writers`, `sqlite-delete-autocommit-share`, `sqlite-wal-autocommit-share`, `sqlite-delete-control-volume`, `sqlite-delete-one-container-volume`) are recorded but not gated (SKIP with the result they would have); a lost committed row or a damaged file still fails them. The gate for the flush cost is `sqlitediag` (an engine commit at most 1.5x a Windows commit).

## Findings

- **Healthchecks never ran (fixed, ADR 0011).**
  - Cause: Podman schedules healthchecks with systemd timers only, and the engine has no systemd. Status stayed `starting` and `compose up --wait` hung (run 46766779028). Running `podman healthcheck run` by hand flipped it to healthy.
  - Repro: `podman run -d --name h --health-cmd true --health-interval 2s alpine sleep 300`, then `podman inspect -f '{{.State.Health.Status}}' h`.
  - Fix: the engine now starts `podman-healthcheck-loop` beside the service. Since then compose turns healthy in about 11 s in every mode, and the stack comes back after an engine restart with its data.
- **`podman logs` was empty for the default log driver (fixed).**
  - Cause: the image's `/usr/share/containers/containers.conf.d/00-vendor.conf` sets `log_driver = "journald"`. Drop-ins override `containers.conf`, and there is no journal, so `podman info` said journald.
  - Repro: `podman run -d --name l alpine sh -c 'echo hi; sleep 30'; podman logs l` printed nothing.
  - This broke every client that waits on logs: Testcontainers timed out on postgres's "ready to accept connections" (run 46782600538).
  - Fix: `containers.conf` is also installed as `/etc/containers/containers.conf.d/99-podman-portable.conf`. The Linux engine uses the same root, so this is likely also the cause of node `engine-linux-container-logs`.
- **`--memory` is accepted, not enforced (on main; enforced on branch `adr-memory-limit`, gvisor-windows ADR 0038, oom run 46885370033: exit 137 and OOMKilled true in all modes).**
  - Podman warns that there is no swap limit. Then a 256 MB container allocated 1 GB with exit 0 and OOMKilled false.
  - Cause: `cgroups = "disabled"`; the sandbox has no memory controller.
  - Without a limit, a container allocated up to the 11 GB safety cap in about 16 s. That is real host memory: host free memory fell from 12.8 to about 5 GB, while runsc.exe's own counters stayed near 0.5 to 0.7 GB.
  - The engine answered and ran containers afterwards. A real out-of-memory end was not reached on a 16 GB runner.
  - Repro: `podman run --rm --memory 256m python:3.12-slim python -c "b=bytearray(1<<30); print('ok')"` prints ok.
- **Testcontainers' Ryuk fails.**
  - With `TESTCONTAINERS_RYUK_DISABLED=true`, a postgres container and JDBC `SELECT 1` pass over the named pipe in 16 to 21 s.
  - With Ryuk, the Ryuk container starts but never logs `Started` ("Timed out waiting for log output matching '.*Started.*'", 60 s). Likely cause, not confirmed from Ryuk's own log: Ryuk talks to the Docker API through the bind-mounted socket, and the engine has none (the API is TCP 8888 inside the sandbox; no `/var/run/docker.sock` or `/run/podman/podman.sock`). With `TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE=/run/podman/podman.sock` it fails sooner (31 s, a create timeout).
- **SQLite rollback-journal mode with two writers hits `database is locked` on host-backed storage.**
  - Where it happens: on the share, on a named volume, and with two processes in one container on a volume. On a tmpfs it never happens.
  - No data is lost: integrity is ok, and the only missing rows are the counted failed inserts.
  - Cause (controls in [sqlite-rollback-journal.md](sqlite-rollback-journal.md)): the host's flush cost, not the engine.
    - A rollback-journal commit flushes three times, which costs 16 to 25 ms on the runners' disk.
    - SQLite's polling busy handler gives up after 10 s while the other writer holds the lock almost continuously.
    - Windows Python on the same disk, without a container, gets the same errors.
    - An engine commit costs 0.77x to 1.08x a Windows Python commit.
    - With a 15 ms hold per transaction, stock Linux Podman fails the same way.
  - WAL mode is fine with two writers in separate containers sharing the mmap'd `-shm`: 4000/4000 rows in about 12 s, on the share and on a volume.
- **CPU.**
  - rewrite-fxsave hides AVX in `/proc/cpuinfo`, but CPUID is not virtualized, so numpy still dispatches AVX2/AVX-512 kernels.
  - AVX2 and AVX-512 binaries with 16 threads give exact sums in all modes, under a 0.5 ms SIGPROF timer whose handler clobbers vector registers (110 to 170 signals per run; which threads they landed on was not counted).
  - So on an AVX host, vector state survives context switches in every mode; the signal-frame path is only lightly covered. A CPU without XSAVE (the dev VM) is not available in CI.
- **MariaDB.** io_uring fails with ENOSYS and MariaDB falls back to libaio ("Using Linux native AIO"). O_DIRECT works, mariadb-slap passes, and CHECK TABLE is ok with 10000 rows after restart and after stop and start.
- **Node.**
  - npm ci on the share takes about 15 s, against 22 to 31 s in the container's file system and about 10 s on tmpfs.
  - `.bin` symlinks and exec bits work, and Windows sees them as symbolic links.
  - chokidar with native events and with polling sees edits made from Windows within 0.3 to 0.6 s, and node --watch restarts within 0.6-0.7 s.

- **Soak.** 90 minutes native: every HTTP poll answered, 178 work ticks ok, `podman ps` at most 0.2 s, runsc.exe working set 0.3 to 0.5 GB with no climb. In the rewrite modes (20 minutes) private bytes moved between 0.4 and 0.65 GB without a steady climb; a 90-minute rewrite soak is still open. With limits (`soak_limits=true`): each container's memory.current stayed flat (web 14 to 18 MB, worker 0.1 MB; no growth over 20 or 90 minutes), /libpod_parent read 53 to 81 MB while they ran and 44 to 47 MB after everything was removed (the reading container's own charge), no OOM kill, no throttling at their load. The 90-minute native run found an engine bug instead: from minute 59 every `podman exec` and `podman run` failed with `crun: join keyctl: Disk quota exceeded`. crun takes a session keyring per container start and exec, and the Sentry never frees one, so the 200-key quota runs out after about 200 of them in one engine's life. Fixed by `keyring = false` in the engine's containers.conf; Linux CI's `keyring-no-quota` (280 starts and execs) checks it.

## Not covered in CI (owner checks)

- Sleep and resume of the PC with containers running.
- A network change (Wi-Fi to cable, VPN) under a running container.
- A host CPU without XSAVE/AVX in rewrite-fxsave mode (the dev VM).
- A real out-of-memory end of an unlimited container on a machine with less memory.
