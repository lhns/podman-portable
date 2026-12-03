package main

const usage = `podman-portable %s: Podman on Linux without root, a VM or a container daemon (unofficial)

One engine per user: all your containers run in one rootless gVisor sandbox that behaves like Linux Podman.

  podman-portable start     [options]   start the engine (the first start of a version unpacks it once) and wait until it answers;
                                        if it already runs, say so and show how to connect
  podman-portable stop                  stop the engine gracefully (SIGTERM, then wait)
  podman-portable status                show the engine and how to connect to it
  podman-portable upgrade               replace a running engine of an older version by this one (stops it, keeps your data,
                                        refreshes installed podman and docker); start does it too when no container runs
  podman-portable logs      [-n N] [-f] show the engine's logs
  podman-portable podman    ARGS...     run the embedded podman client against your engine (starts it if needed)
  podman-portable docker    ARGS...     the same for the Docker CLI (docker compose included)
  podman-portable install   [--force]   put podman, docker and podman-portable on your PATH (opt-in); uninstall removes them
  podman-portable uninstall [--purge-data]   remove the unpacked files; refuses while the engine runs

start options:
  --share DIR            folder containers may bind-mount from (visible in the engine at the same path)
  --storage-driver D     overlay (default) or vfs; the data folder keeps the driver it was made with
  --disk-reserve MIB     free space the engine keeps on the volumes of the data folder and the share (default 256, 0 = off):
                         containers get ENOSPC with that much left, so the engine can still record exit codes and answer
  --timeout SECONDS      how long start waits for the engine (default 300)

Needs unprivileged user namespaces; see the README if start reports they are blocked.
`
