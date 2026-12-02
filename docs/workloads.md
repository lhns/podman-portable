# Real workloads

Verdict: in all three modes the engine runs every workload: Node on a share, compose with healthchecks, MariaDB, SQLite WAL, headless Chromium, Testcontainers, a 90-minute soak, and AVX/AVX-512 code. Two engine-config bugs were found and fixed here: healthchecks never ran, and `podman logs` was empty by default. Two limits remain: `--memory` is not enforced, and Testcontainers' Ryuk can't reach a Docker socket. No failure was in the gVisor port itself.

These checks are not release gates. Workflow `.github/workflows/workloads.yml` (dispatch only) runs one job per workload and mode on a fresh Windows runner, as a fresh standard user, against the single exe. The scripts are in `ci/workloads/<name>/`. Each job writes `WL <workload> <check> PASS|FAIL|INFRA|SKIP` lines; the `table` job renders them.

| workload | native | rewrite | rewrite-fxsave | run |
|---|---|---|---|---|
| node (npm ci, watchers on a share) | pass | pass | pass | 46799071693 |
| compose (app + postgres + redis, healthchecks, engine restart) | pass | pass | pass | 46794922755 |
| mariadb (O_DIRECT, native AIO, slap, durability) | pass | pass | pass | 46779341886 |
| sqlite on a share (two writers) | WAL pass; DELETE: busy timeouts | same | same | 46794922755 |
| chromium (playwright image, JIT, screenshot, /dev/shm) | pass | pass | pass | 46782600538 |
| testcontainers (Windows JVM over the pipe) | pass without Ryuk; Ryuk fails | same | same | 46794922755 |
| soak (90 min native, 20 min others) | pass | pass | pass | 46782600538 |
| oom (`--memory`, unlimited allocation) | engine survives; limit not enforced | same | same | 46782600538 |
| cpu (AVX2/AVX-512 binaries, numpy/OpenBLAS) | pass | pass | pass | 46782600538 |
| probes (default-driver logs, loopback TCP) | pass | pass | pass | 46794922755 |

## Findings

- **Healthchecks never ran (fixed, ADR 0010).**
  - Cause: Podman schedules healthchecks with systemd timers only, and the engine has no systemd. Status stayed `starting` and `compose up --wait` hung (run 46766779028). Running `podman healthcheck run` by hand flipped it to healthy.
  - Repro: `podman run -d --name h --health-cmd true --health-interval 2s alpine sleep 300`, then `podman inspect -f '{{.State.Health.Status}}' h`.
  - Fix: the engine now starts `podman-healthcheck-loop` beside the service. Since then compose turns healthy in about 11 s in every mode, and the stack comes back after an engine restart with its data.
- **`podman logs` was empty for the default log driver (fixed).**
  - Cause: the image's `/usr/share/containers/containers.conf.d/00-vendor.conf` sets `log_driver = "journald"`. Drop-ins override `containers.conf`, and there is no journal, so `podman info` said journald.
  - Repro: `podman run -d --name l alpine sh -c 'echo hi; sleep 30'; podman logs l` printed nothing.
  - This broke every client that waits on logs: Testcontainers timed out on postgres's "ready to accept connections" (run 46782600538).
  - Fix: `containers.conf` is also installed as `/etc/containers/containers.conf.d/99-podman-portable.conf`. The Linux engine uses the same root, so this is likely also the cause of node `engine-linux-container-logs`.
- **`--memory` is accepted, not enforced.**
  - Podman warns that there is no swap limit. Then a 256 MB container allocated 1 GB with exit 0 and OOMKilled false.
  - Cause: `cgroups = "disabled"`; the sandbox has no memory controller.
  - Without a limit, a container allocated up to the 11 GB safety cap in about 16 s. That is real host memory: host free memory fell from 12.8 to about 5 GB, while runsc.exe's own counters stayed near 0.5 to 0.7 GB.
  - The engine answered and ran containers afterwards. A real out-of-memory end was not reached on a 16 GB runner.
  - Repro: `podman run --rm --memory 256m python:3.12-slim python -c "b=bytearray(1<<30); print('ok')"` prints ok.
- **Testcontainers' Ryuk fails.**
  - With `TESTCONTAINERS_RYUK_DISABLED=true`, a postgres container and JDBC `SELECT 1` pass over the named pipe in 16 to 21 s.
  - Ryuk bind-mounts the Docker socket, and the engine has none: the API is TCP 8888 inside the sandbox, and there is no `/var/run/docker.sock` or `/run/podman/podman.sock`.
- **SQLite rollback-journal mode with two writers hits `database is locked` on host-backed storage.**
  - Where it happens: on the share, on a named volume, and with two processes in one container on a volume. On a tmpfs it never happens.
  - It is not a locking bug: integrity is ok, and the only missing rows are the counted failed inserts.
  - The cause is that a commit there costs 15 to 19 ms (one writer: 2000 commits in 30 to 39 s). The other writer then holds the lock almost continuously, and SQLite's polling busy handler gives up after 10 s.
  - WAL mode is fine with two writers in separate containers sharing the mmap'd `-shm`: 4000/4000 rows in about 12 s, on the share and on a volume.
- **CPU.**
  - rewrite-fxsave hides AVX in `/proc/cpuinfo`, but CPUID is not virtualized, so numpy still dispatches AVX2/AVX-512 kernels.
  - AVX2 and AVX-512 binaries under a 0.5 ms SIGPROF that clobbers vector registers give exact sums, with 16 threads, in all modes.
  - So on an AVX host, vector state is preserved in every mode. A CPU without XSAVE (the dev VM) is not available in CI.
- **MariaDB.** io_uring fails with ENOSYS and MariaDB falls back to libaio ("Using Linux native AIO"). O_DIRECT works, mariadb-slap passes, and CHECK TABLE is ok with 10000 rows after restart and after stop and start.
- **Node.**
  - npm ci on the share takes about 15 s, against 22 to 31 s in the container's file system and about 10 s on tmpfs.
  - `.bin` symlinks and exec bits work, and Windows sees them as symbolic links.
  - chokidar with native events and with polling sees edits made from Windows within 0.3 to 0.6 s, and node --watch restarts within 0.6-0.7 s.

## Not covered in CI (owner checks)

- Sleep and resume of the PC with containers running.
- A network change (Wi-Fi to cable, VPN) under a running container.
- A host CPU without XSAVE/AVX in rewrite-fxsave mode (the dev VM).
- A real out-of-memory end of an unlimited container on a machine with less memory.
