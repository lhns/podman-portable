package main

const usage = `podman-portable %s: Podman on Windows without admin rights, Hyper-V, WSL or a VM (unofficial)

One engine per Windows user: all your containers run in one sandbox that behaves like Linux Podman.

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
  podman-portable uninstall [--purge-data]   remove the unpacked files; refuses while an engine runs
  podman-portable android start [--timeout S] [--storage-driver D] [--disk-reserve MIB]   start Android (redroid)
  podman-portable android stop | status | logs [-n N] [-f]   stop, show or read the logs of the android engine
  podman-portable android reset [--yes]   delete Android's data (container and volume android-data)
Android runs in its own engine instance (own sandbox, data and podman connection) and is reached with adb at 127.0.0.1:5555.

start options:
  --share DIR            Windows folder containers may bind-mount from (appears as /mnt/<drive>/<path>)
  --share-handles H      short (default): the engine closes a share file's handle after each call, so Windows programs
                         can always replace or lock it; parked: keeps it open about 1 s after repeated use (faster syncs,
                         but meanwhile a Windows safe save of that file fails). Databases belong on volumes either way
  --storage-driver D     overlay (default) or vfs; the data folder keeps the driver it was made with
  --disk-reserve MIB     free space the engine keeps on the volumes of the data folder and the share (default 256, 0 = off):
                         containers get ENOSPC with that much left, so the engine can still record exit codes and answer
  --text-cache-mb MB     fix the engine's cache of patched code at MB (64..8192); by default it starts at 384 MB, grows for
                         large programs such as ClickHouse (up to 1 GiB or a tenth of the memory) and shrinks back when idle
  --timeout SECONDS     how long start waits for the engine (default 300)
`
