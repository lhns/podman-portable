# 0019. Store re-check after outside changes

- Status: Accepted (owner asked for the advisor's recommendation and did not object, 2026-12-10)
- Date: 2026-12-08

## Context
ADR 0016 checked the store once and wrote a marker. On a dev machine whose data folder was under `%TEMP%`, a Temp cleaner that deletes by last-access age removed most regular files of image layers while the engine was stopped. The marker was already there, so the damage stayed silent. The files looked unread for months because containers/storage sets atime to the tar's old time and the gofer wrote it to NTFS as the access time. Podman's `system check --quick` does not see missing files in a layer; the full check does, names every image using a damaged layer and, with repair, removes them.

## Decision
- At each start the launcher runs the full check with repair if the marker `store-check-v1` is missing, or if a host-side scan finds an image layer changed from outside: a directory under `overlay/<id>/diff` (diff root included) with a write time later than both the marker and the layer's `link` file. Deleting a file bumps its directory's write time. Container layers (`containers.json`) and volatile layers are skipped. The scan lists directories only, no file stats; the cost is one directory walk of the image layers at every start. The marker is rewritten after every finished check; its mtime is the stamp. The scan runs on Linux too, where the store is also a plain host folder.
- On Windows a start prints a warning when the data folder is inside the Temp folder.
- The store bind gets `host-atime` (gvisor-windows ADR 0055), so guests cannot set atime in the store and NTFS keeps its own access time. Consequence: `touch -a`, `cp -p` and `tar` do not set atime on files in images, containers and volumes there. An older runsc ignores the option with a log warning.

## Consequences
- host-atime only delays the loss: a cleaner still deletes files that nobody reads. The real protection is a data folder outside `%TEMP%`.
- An image that lost files is removed (its containers stay) and has to be pulled again; the start says so.
- A directory time changed by anything else than a deletion (a restore from backup, antivirus touching times) causes one extra full check, which is the cost of the signal.
