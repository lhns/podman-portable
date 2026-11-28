#!/usr/bin/env bash
# Packs runsc.exe, podman.erofs and the stock clients (podman.exe, docker.exe, docker-compose.exe) into the launcher's payload (zstd, plus payload.json with the hashes of the unpacked files).
# Usage: pack.sh <runsc.exe> <podman.erofs> <outdir> <clients dir (ci/fetch-clients.sh windows)>
set -euo pipefail
runsc=$1 erofs=$2 out=$3 clients=$4
here=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$out/payload"
cp "$runsc" "$out/runsc.exe"; cp "$erofs" "$out/podman.erofs"
zstd -q -19 -T0 -f "$out/runsc.exe" -o "$out/payload/runsc.exe.zst"
zstd -q -19 -T0 -f "$out/podman.erofs" -o "$out/payload/podman.erofs.zst"
mkdir -p "$out/clients"
for c in podman.exe docker.exe docker-compose.exe; do cp "$clients/$c" "$out/clients/$c"; zstd -q -19 -T0 -f "$out/clients/$c" -o "$out/payload/clients__$c.zst"; done
python3 - "$out" "$here" <<'PY'
import hashlib, json, os, sys
out, here = sys.argv[1:3]
def info(n):
    p = os.path.join(out, n); h = hashlib.sha256()
    with open(p, 'rb') as f:
        for b in iter(lambda: f.read(1 << 20), b''): h.update(b)
    return {'name': n, 'size': os.path.getsize(p), 'sha256': h.hexdigest()}
read = lambda n: open(os.path.join(here, n)).read().strip()
json.dump({'files': [info('runsc.exe'), info('podman.erofs')] + [info('clients/' + c) for c in ('podman.exe', 'docker.exe', 'docker-compose.exe')], 'image': read('engine/IMAGE'),
           'podmanVersion': read('engine/PODMAN_VERSION'), 'gvisorWindowsRef': read('GVISOR_WINDOWS_REF')},
          open(os.path.join(out, 'payload', 'payload.json'), 'w'), indent=1)
PY
ls -l "$out/payload"
