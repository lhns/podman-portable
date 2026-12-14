# Workload: agent-workspace on the docker shim

**Verdict:** On the gvisor-windows pin of the v0.7.0 merge train, agent-workspace's harnesses run on podman-portable's docker as a standard user: the published harness images unpack, `claude --version`, `opencode --version` and hermes (on the Python uv downloads) run in all three modes, and every harness passes agent-workspace's smoke test (runs 47108244730, 47118203318). The Linux leg failed on an agent-workspace uid choice (`.claude not writable`, the same on stock rootless Podman; below); agent-workspace PR #78 (merged, now ee8d8939d) fixed it and the leg passes (run 47935285309). Not ours: agent-workspace's own hermes-state script on its Linux image.

In detail: `run-agent.bat` picks the Linux images, its compose binds of the checkout and the workspace work, the agent user (uid 1000) writes into the workspace, `git status` works and agent-workspace's start and launch tests pass. Every published harness image fails to unpack (lchown of a symlink), and in the locally built images native binaries fail to execute with ENOMEM (claude, cline, hermes' Python): they are non-PIE programs fixed at 0x200000, below the engine's guest range (gvisor-windows results 3k, ADR 0035).

CI: `.github/workflows/workloads-agent-workspace.yml` (dispatch only), scripts `ci/workloads/agent-workspace/`. agent-workspace at ee8d8939d (the workflow's `aw_ref` input; runs before the Linux fix used 7d66d0b), as a fresh standard user, `C:\aw` as the share, the checkout at `C:\aw\agent-workspace` and also the workspace (as in agent-workspace's own Windows CI). No API keys.

| run | head | what it shows |
|---|---|---|
| [46765548998](https://github.com/lhns/podman-portable/actions/runs/46765548998) | 1ea5e43 (main's engine) | every compose bind fails (`statfs /C:\aw\...`), auto-start loses the share |
| [46765616168](https://github.com/lhns/podman-portable/actions/runs/46765616168) | 1ea5e43 | ci.yml, native: acceptance EXTRA `compose-bind-windows-path` and `autostart-keeps-share` FAIL, all else green |
| [46768117044](https://github.com/lhns/podman-portable/actions/runs/46768117044) | 3ed76bf (marker, share kept) | compose binds pass; uid 1000 cannot write the share (`Permission denied` on `shared/.launch`) |
| [46768740146](https://github.com/lhns/podman-portable/actions/runs/46768740146) | 3ed76bf | ci.yml, three modes: green |
| [46771464990](https://github.com/lhns/podman-portable/actions/runs/46771464990) | ec4bd05 (share modes) | the harness results below; hermes cancelled by the next push after about 45 min |
| [46771662469](https://github.com/lhns/podman-portable/actions/runs/46771662469) | ec4bd05 | ci.yml, three modes, with `share-non-root`: green |
| [46777886209](https://github.com/lhns/podman-portable/actions/runs/46777886209) | af7703f | diagnostics: stdin EOF, lchown, binaries, leftovers |
| [46783387330](https://github.com/lhns/podman-portable/actions/runs/46783387330) | 1bb1114 | claude --version in each mode; hermes to the end (79 min, every step fails building the image) |
| [46790276190](https://github.com/lhns/podman-portable/actions/runs/46790276190) | 5cc93c5 | the dispatch form: `exe_run=46783387330`, no harnesses, no modes: build skipped, probe green |
| [47108244730](https://github.com/lhns/podman-portable/actions/runs/47108244730) | merge train, gvisor-windows 1ac13eafe (ADR 0035, 0040) | harness images unpack; claude, cline, opencode, pi and hermes pass their smoke test (native); `claude --version` 2.1.329 in all three modes; piped stdin ends a compose run; Linux leg and hermes-state fail |
| [47118203318](https://github.com/lhns/podman-portable/actions/runs/47118203318) | merge train, gvisor-windows ec7f90b65, harness jobs in three modes | opencode 1.19.6 and hermes (Python 3.14.9) `--version` and smoke test in native, rewrite and rewrite-fxsave; hermes-state not counted (agent-workspace issue); Linux leg fails |

## Fixes on this branch (ADR 0010)

1. **Compose bind paths.** docker-compose.exe sends `C:\aw\agent-workspace\agents` to the Docker API untranslated; the engine answered `statfs /C:\aw\...: no such file or directory` (long syntax) or `incorrect volume format` (short syntax). The engine image's machine marker is now `hyperv` instead of `qemu`, so Podman's API server maps Windows paths to `/mnt/c/...` (port forwarding stays on). All five spellings pass (long absolute, long relative, `create_host_path: false`, short relative, short absolute).
2. **Share writable by non-root users.** The host-folder backend showed Windows-made files as root's, 0644/0755; agent-workspace's agent (uid 1000) got `Permission denied`. The share is now mounted with `dir-mode=0777,file-mode=0777` (Docker Desktop's view); a mode the guest sets is kept (`umask 077; touch` gives 600).
3. **Auto-start keeps the share.** A `docker` call that starts a stopped engine started it without the share (`statfs /mnt/c/aw/cb/d`); `start` now records its share and the auto-start uses it.

Each has a check in ci.yml's acceptance (`compose-bind-windows-path`, `share-non-root`, `autostart-keeps-share`) and in the workload's probe job.

## What works

- **Platform:** `docker info -f "{{.OSType}}"` exits 125 (`can't evaluate field OSType in type system.infoReport`; Podman's info has no such field) and prints nothing on stdout; run.bat treats anything but `windows` as Linux, so Linux is picked by its fallback. `{{.Host.OS}}` gives `linux`. `{{json .SecurityOptions}}` fails the same way (run.sh's rootless check finds nothing).
- **Launcher core and harness containers** (`docker compose run` of `base` and the harness), the workspace at its host path (`/c/aw/agent-workspace`), uid 1000 writing into it (`ls -ln`: the checkout shows as `0 0 drwxrwxrwx`), files both ways, `git status` (`HEAD detached at ee8d8939d, nothing to commit`), agent-workspace's `start.test.sh` and `launch.test.sh`, the remote-docker client in the image.
- **pi**: agent-workspace's smoke test passes (version, self-update off, state and cache writable, the TUI stays up 25 s in a pty).
- **AGENTS_DOCKER=remote-docker**: without a token it prints one line (`agent-workspace docker: not enrolled; continuing without Docker. ...`) and runs the command (`Docker version 29.9.2, build remote-docker 0.16.5`, empty `DOCKER_HOST`). A real session needs a remote-docker account and token, which CI does not have: not verified. It does not use podman-portable's engine at all.

## Fixed on the merge train (2026-12-03)

- Harness images unpack: the dangling-symlink lchown (gvisor-windows `fs-dangling-symlink-owner`).
- Native binaries based at 0x200000 or 0x1ff000 start (claude, cline, opencode, uv's Python): stubs are created with the low guest range reserved (gvisor-windows ADR 0035, ADR 0043), and opencode in the rewrite modes needs the %fs indirect-branch fix as well.
- Piped stdin ends a `docker compose run` (probe `stdin-eof-compose-run` exit 0; gvisor-windows `runsc-stdin-eof-compose`).

The rows below are the findings before these fixes.

**agent-workspace issue, not counted:** `tests/hermes-state.test.sh` (agent-workspace ee8d8939d) runs under `set -u` and reads `HERMES_HOME`, which only agent-workspace's Windows image sets (`agents/hermes/Dockerfile.windows`, its ADR 27); on the Linux image every hermes-state step stops with `HERMES_HOME: unbound variable`. The workload records it as INFO.

## What fails, and whose it is

| finding | evidence | owner |
|---|---|---|
| **Every published harness image fails to unpack**: `lchown /home/agent/.npm-global/bin/<harness>: no such file or directory` (claude, cline, opencode, pi), for hermes `lchown .../uv/sdists-v10/.../hermes_agent-0.0.0-0.editable-py3-none-any`; the base image unpacks. The launcher then builds the image locally. Probe: `chown -h` of a dangling symlink fails with ENOENT on a volume (the storage folder) and is silently dropped on the share. | probe `lchown-symlink-*`, harness logs | gvisor-windows (host-folder lchown follows the link) |
| **Native harness binaries do not start**: `claude --version` exits 126 (`Cannot allocate memory`; a 377 MB ELF), cline's `spawnSync .../bin/.cline ENOMEM` (a 161 MB file); opencode's postinstall finds no working binary package, also in a plain container; hermes' build fails when uv runs the Python it downloaded (`Failed to query Python interpreter ... python3.14: Cannot allocate memory (os error 12)`), so every hermes step fails after a 5-minute build. claude fails the same in native, rewrite and rewrite-fxsave (run 46783387330). pi (plain JavaScript) works. | harness `binary-*`, `opencode-diag` | gvisor-windows: the load address, not the size; claude, opencode and uv's Python are non-PIE at 0x200000 (0x1ff000), below the guest range at 0x400000, where Windows keeps each stub's PEB and TEB (results 3k; fix behind a switch, ADR 0035) |
| **Piped stdin does not end a `docker compose run`**: `echo hello \| docker compose run -T` prints `hello` and keeps running; `echo hello \| docker run -i` (podman client, unix socket) ends. agent-workspace's "piped stdin reaches the harness" hangs the same way. | probe `stdin-eof-*` | suspected: half-close not relayed by runsc's `--pipe-forward` (compose uses the named pipe); not isolated |
| **A bind outside the share** fails with `statfs /mnt/c/Users/.../aw-outside: no such file or directory` (compose and docker run): the engine sees only the share. | probe | by design (gvisor-windows ADR 0018); the launcher now says after the failed call that the folder is outside the share and how to share it (acceptance `bind-outside-share`) |
| **run.bat prints "Access is denied." on most launches, and `shared\.last-harness` stays at an earlier run's** (its timestamp lags the last launch; the launch dir is still removed). Inferred: its `move` onto `.last-harness` fails because the launcher core read that file less than a second before (gvisor-windows ADR 0032, parked handles). | harness and time `leftovers-*` | fixed by short handles on the share (podman-portable ADR 0014, default from share-handle-option): the move worked in every run (run 46865469304, `.last-harness` written 2 s before the end against 69 s and 115 s with parked handles) |
| **Linux leg** (claude): `/home/agent/.claude not writable`, and `touch` in the workspace is denied. Fixed in agent-workspace PR #78; green at ee8d8939d. | job `linux`, run 47218280681; passing: 47935285309 | agent-workspace (below) |

## The Linux leg: agent-workspace's uid remap on a rootless engine

podman-portable's Linux engine is rootless: the host user is root in the sandbox, as with stock rootless Podman and rootless Docker. A container sees the user's files as `0:0`; root in the container creates files the host user owns; any other uid cannot create files in the user's folders. agent-workspace's `run.sh` (ADR 29 there) remaps its agent user to the host uid unless `docker info -f '{{json .SecurityOptions}}'` contains `name=rootless`. Podman's info has no `SecurityOptions` field, so it remaps on every Podman, and the agent (uid 1002 in CI) cannot write `.claude` (a bind of the checkout) or the workspace.

Run 47218280681, same lines without agent-workspace (`AW INFO bind-*` and the job's control step):

| engine | owner of the user's folder in a container | `--user <host uid>` creates a file | root creates a file |
|---|---|---|---|
| podman-portable (Linux) | `0:0` | Permission denied | yes, owned by the host user |
| stock rootless Podman (runner) | `0:0` | Permission denied | (not run) |
| rootful Docker (runner) | `1001:1001` | yes | (not run) |

So agent-workspace failed the same on stock rootless Podman; podman-portable was not changed for it. agent-workspace PR #78 (ADR 30 there, merged, now ee8d8939d) detects a rootless engine by a probe (a read-only bind and `stat -c %u`, owner 0 means rootless) and runs the agent as uid 0 there; the Linux leg passes with it (run 47935285309). A check of `{{.Host.Security.Rootless}}` would not have worked, as podman-portable's engine reports `Host.Security.Rootless: false` (Podman runs as root inside the sandbox), so a check of that flag does not see it.

## Replace by rename while a container reads (gvisor-windows ADR 0032)

The measurements below are with parked handles on the share, the default before ADR 0014. With short handles (`--share-handles short`, now the default), run 46865469304: 0 of 20 saves refused with a reader every 0.5 s or every 2 s, and the first save after the reader stopped worked at once; parked in the same run gave 20 of 20 and 5 of 20.

From Windows, `MoveFileExW(tmp, f.txt, MOVEFILE_REPLACE_EXISTING)` (an editor's safe save), 20 saves 250 ms apart, each retried every 50 ms for up to 5 s, while a container `cat`s the file in a loop (run 46777886209; 46768117044, 46771464990 and 46783387330 agree):

| reader | saves failing the first try | time until the save succeeds |
|---|---|---|
| none | 0 of 20 | - |
| every 0.5 s | 20 of 20 | never within 5 s (ERROR_ACCESS_DENIED, 5) |
| every 2 s | 5 or 6 of 20 | at most 1.0 to 1.3 s per run (averages 0.8 to 1.2 s) |
| reader stopped | the first try right after `rm -f` fails | 0.5 to 0.9 s (five runs) |

After a successful save the container reads the new content. So a file a container reads at least once a second cannot be replaced by rename at all; with slower reads about a quarter of the saves wait up to 1.3 s.

## Launch time

`run-agent.bat --harness claude --exec true` (the launcher core container, then the harness container), seconds, run 46777886209 (46771464990 and 46783387330 agree within 1 s, apart from one 12.7 s warm run):

| mode | first (pulls base, builds claude) | warm (3 runs) | after `stop` (auto-start) | warm again |
|---|---|---|---|---|
| native | 107 | 4.8, 5.4, 4.7 | 10.2 | 8.2 |
| rewrite | 89 | 4.8, 4.5, 4.5 | 8.1 | 4.3 |
| rewrite-fxsave | 107 | 6.0, 5.7, 6.0 | 9.6 | 5.5 |

`docker compose run --rm --entrypoint true base` alone takes 1.3 to 1.6 s; `docker run --rm alpine true` 3.2 to 7.2 s. The first launch includes a local build of the claude image because the published one does not unpack (above).

## What agent-workspace would need (not changed here)

- Nothing for the platform: Linux is picked by the fallback. A check of `{{.Host.OS}}` (Podman) besides `{{.OSType}}` (Docker) would make it explicit.
- The checkout and the workspace must both be under podman-portable's `--share`; its README could say so (one share, e.g. `podman-portable start --share C:\code` with the checkout and projects under it).
- `run.bat`: nothing with short handles on the share (the default, ADR 0014). With `--share-handles parked` its `move /y ... shared\.last-harness` would need a retry for about a second.
- Piped stdin: until the EOF gap is fixed, `run-agent` with piped stdin does not end.
- Images: none, once gvisor-windows unpacks symlinks and executes large binaries; until then claude, cline and opencode cannot run.
