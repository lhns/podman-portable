# 0016. Store check once after upgrade

- Status: Accepted (coordinator, for v0.7.0)
- Date: 2026-12-03

## Context
v0.5.0 and v0.6.0 could leave a half-removed image layer when an image with NTFS directory symlinks was removed: the layer stays in `overlay-layers/layers.json`, its `overlay/<id>/diff` folder is gone. Using such an image fails with `Stat .../overlay/<id>/diff: no such file or directory`. gvisor-windows results 3s stops new builds from creating these layers, but nothing repairs old stores.

## Decision
Once per store, right after the engine first answers on a start (fresh start and upgrade restart, Windows and Linux), the launcher calls Podman's store check with repair (`POST /libpod/system/check?repair=true`) and then writes `<data>\store-check-v1`. Damaged images are removed and named on stderr; a clean store prints nothing. `repair_lossy` is not used, so containers are never removed. A failed call prints one warning, leaves no marker (it retries on the next start) and never fails `start`.

## Consequences
- One-time cost at the first start of a store (seconds for a small store, longer for a big one with the full check).
- An image removed this way has to be pulled again; its containers stay.
- A later version that needs another check bumps the marker name.
