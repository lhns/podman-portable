# Feature sweep: Podman features no CI had run

Node `ci-cli-surface-sweep` (source list: [parity audit](reviews/2026-12-08-parity-audit.md), "not in CI at all"). Measured, not fixed.

- Workload `ci/workloads/sweep/` (one info check per feature, none gates). Run with `workloads=sweep modes=native,rewrite,rewrite-fxsave,linux,stock`.
- Runs: 48425349335 (first, script bugs), 48429064815 (second, alpine has no `httpd`, so the port rows were invalid), **48432496498** (final: native, linux, stock; rewrite and rewrite-fxsave gave the same pass/fail as native in 48425349335 and 48429064815, rows that were valid there).
- Windows engine = native, rewrite and rewrite-fxsave legs (same result in all three). Linux engine = podman-portable's Linux engine with the 6.2.0 client. Stock = Podman 5.7.0 on the ubuntu runner, rootless, as a fresh user. Versions differ from the engines' 6.2, which could explain small differences.
- Words: **works** = the check passed; **differs** = failed where stock works; **unsupported** = fails on stock too (not a podman-portable gap); **n/a**; **unmeasured** = the control failed for a CI reason.

## Table

| Feature | Windows engine | Linux engine | Stock | Tree node |
|---|---|---|---|---|
| `--restart on-failure:3` (exit 3, restarts) | works (count 3) | works | works | none needed |
| `--restart always` on a container that exits 0 | works | works | works | none needed |
| restart always / unless-stopped after an engine restart | works (fixed: the engine runs podman-restart.service's command at start; was: stays exited) | works (same) | n/a (no daemon; boot needs podman-restart.service) | `pp:engine-restart-policy-on-start` (done) |
| `podman secret create`, `--secret` as file and as env | works | works | works | none needed |
| `kube play` of a pod yaml, hostPort, `kube down` | works | works | works | none needed |
| private registry (registry:2, htpasswd): `login`, bad login rejected, `push`, wrong creds rejected, pull back, via `127.0.0.1:<published port>` | works | works | works | none needed |
| `--network none` (only `lo`, no egress) | works | works | works | none needed |
| `--dns`, `--dns-search` (in resolv.conf) | works | works | works | none needed |
| `-p 18353:5353/udp` | differs: run fails, exit 126 "only tcp is forwarded" | differs: same | works (datagram arrives) | `gw:net-udp-publish` |
| `-p 127.0.0.2:18080:80` | differs: `podman port` shows 127.0.0.2, but the server answers on 127.0.0.1:18080 and not on 127.0.0.2 | differs: same | works (127.0.0.2 only) | `gw:net-publish-host-ip` |
| plain `-p 127.0.0.1:18081:80` (control) | works | works | works | none needed |
| `pod create -p`, second container reaches the first on localhost | works | works | works | none needed (see below) |
| `--device /dev/null:/dev/x` | works | works | works | none needed |
| `--device /dev/fuse` | differs: `stat /dev/fuse: no such file` | works | works | `pp:engine-win-device-fuse` (new) |
| `container checkpoint` / `restore` | unsupported: criu not found | unsupported: "requires root" | unsupported: "requires root" (rootless; rootful with criu not compared) | none (recorded in limits.md) |
| `--stop-signal SIGUSR1` | works | works | works | none needed |
| `--stop-timeout 3` (stop 4.5 s, 3.7 s; stock 3.5 s) | works | works | works | none needed |
| `--health-start-period` | works | works | unmeasured: scheduled checks never ran on stock in this CI session; `podman healthcheck run` made it healthy | none needed |
| startup healthcheck status, by hand (`health-startup-status`) | works: starting, starting, starting, unhealthy after 3 failing startup runs (`--health-retries 3`), healthy once it passes, as Podman 6.2's code | works (same) | differs by version: Podman 5.7 stays starting (it counted a failing startup check as inside the start period; 6.2 counts it toward the retries) | `pp:engine-startup-healthcheck` |
| startup healthcheck scheduling (`health-startup-interval`) | differs, fix on branch parity-defects (green run pending): the engine ran every check at the regular interval, so a 2 s startup check first ran at 60 s (workloads 49513390508) | differs (same) | not run: timers do not run for the CI user | `pp:engine-startup-healthcheck` |
| `podman cp` (file and directory, both ways) | works | works | works | none needed |
| `exec -t` with no tty on the client | works | works | works | none needed |
| `exec -it` through a real pty | not run (no pty on the Windows runner) | works | works | none needed |
| `stats --no-stream` | works (shows MemTotal 2.147 GB, see `gw:sentry-meminfo-windows`) | works | works | none needed |
| `logs --tail`, `logs --since` | works | works | works | none needed |
| `system df`, `image prune`, `volume export` / `import` | works | works | works | none needed |

## Notes

- **Pod published ports and kube hostPort work.** Run 48429064815 showed them failing, but the web server (`httpd`) did not exist in alpine, so the pod's web container had exited with 127. With busybox they pass on both engines and stock; no defect and no node.
- **Host IP in `-p`**: the engines bind the published port on `127.0.0.1` whatever host IP is given. The port is reachable on 127.0.0.1 although the user asked for 127.0.0.2, so a host-IP `-p` (also `0.0.0.0` or a LAN address) behaves as if it were `127.0.0.1`. Already in `gw:net-publish-host-ip`; this is the first measurement.
- **UDP**: the run itself fails on both engines (the gateway forwarder refuses), so containers with `/udp` ports cannot start at all, while the audit left open whether Podman would carry on.
- **Startup healthcheck**: the engines run Podman 6.2, whose `podman healthcheck run` counts a failing startup check (outside `--health-start-period`) toward `--health-retries`, so `unhealthy` after 3 failures is Podman's own behaviour (libpod/healthcheck.go `runHealthCheck`, v6.2.0; v5.7.0 treated every startup run as inside the start period and stayed `starting`, as the stock leg shows with runs by hand). What differed was the engine's scheduling: it ran every check at the regular interval. The fix on branch parity-defects follows Podman's timers (see the node).
- **Registry**: push, login and auth work through the remote API on both engines, with the registry reached at `127.0.0.1:<published port>`. A registry only reachable from the host's network (not published) was not tried.
- **Restart after an engine restart** was the known gap, closed by `pp:engine-restart-policy-on-start`: the engine runs `podman start --all --filter should-start-on-boot=true` once the service answers. The control container without a policy and an unless-stopped container stopped by the user stay down; the sweep gates all four checks.
- Not measured: `exec -it` with a Windows console, rootful stock Podman (checkpoint needs it), Podman 6.2 as the stock client.
