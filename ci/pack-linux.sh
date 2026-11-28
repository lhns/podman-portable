#!/usr/bin/env bash
# Packs the Linux payload into the launcher's embed folder: runsc, its sidecars (gvisor-bin/*) and the engine rootfs tar,
# each zstd-compressed (assets/<name with / as __>.zst), plus payload.json with the hashes of the unpacked files.
# Usage: pack-linux.sh <dir with runsc and gvisor-bin/> <rootfs.tar> <outdir> <clients dir (ci/fetch-clients.sh linux)>
set -euo pipefail
src=$1 tar=$2 out=$3 clients=$4
here=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$out/payload" "$out/stage/gvisor-bin" "$out/stage/clients"
cp "$src/runsc" "$out/stage/runsc"; cp "$src"/gvisor-bin/* "$out/stage/gvisor-bin/"; cp "$tar" "$out/stage/rootfs.tar"; cp "$clients/podman" "$clients/docker" "$clients/docker-compose" "$out/stage/clients/"
(cd "$out/stage" && for f in runsc gvisor-bin/* clients/* rootfs.tar; do zstd -q -19 -T0 -f "$f" -o "../payload/${f//\//__}.zst"; done)
python3 - "$out" "$here" <<'PY'
import hashlib, json, os, sys
out, here = sys.argv[1:3]
stage = os.path.join(out, 'stage')
def info(n, **kw):
    p = os.path.join(stage, n); h = hashlib.sha256()
    with open(p, 'rb') as f:
        for b in iter(lambda: f.read(1 << 20), b''): h.update(b)
    return dict({'name': n, 'size': os.path.getsize(p), 'sha256': h.hexdigest()}, **kw)
names = ['runsc'] + sorted('gvisor-bin/' + n for n in os.listdir(os.path.join(stage, 'gvisor-bin')))
names += ['clients/' + n for n in ('podman', 'docker', 'docker-compose')]
files = [info(n) for n in names] + [info('rootfs.tar', extract='rootfs')]
read = lambda n: open(os.path.join(here, n)).read().strip()
json.dump({'files': files, 'image': read('engine/IMAGE'), 'podmanVersion': read('engine/PODMAN_VERSION'),
           'gvisorWindowsRef': read('GVISOR_WINDOWS_REF')}, open(os.path.join(out, 'payload', 'payload.json'), 'w'), indent=1)
PY
rm -rf "$out/stage"
ls -l "$out/payload"
