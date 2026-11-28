#!/usr/bin/env bash
# Packs runsc.exe and podman.erofs into the launcher's payload (zstd, plus payload.json with the hashes of the
# unpacked files) and into the zip asset.
# Usage: pack.sh <runsc.exe> <podman.erofs> <version> <outdir>
set -euo pipefail
runsc=$1 erofs=$2 version=$3 out=$4
here=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$out/payload" "$out/zip"
cp "$runsc" "$out/runsc.exe"; cp "$erofs" "$out/podman.erofs"
zstd -q -19 -T0 -f "$out/runsc.exe" -o "$out/payload/runsc.exe.zst"
zstd -q -19 -T0 -f "$out/podman.erofs" -o "$out/payload/podman.erofs.zst"
python3 - "$out" "$here" <<'PY'
import hashlib, json, os, sys
out, here = sys.argv[1:3]
def info(n):
    p = os.path.join(out, n); h = hashlib.sha256()
    with open(p, 'rb') as f:
        for b in iter(lambda: f.read(1 << 20), b''): h.update(b)
    return {'name': n, 'size': os.path.getsize(p), 'sha256': h.hexdigest()}
read = lambda n: open(os.path.join(here, n)).read().strip()
json.dump({'files': [info('runsc.exe'), info('podman.erofs')], 'image': read('engine/IMAGE'),
           'podmanVersion': read('engine/PODMAN_VERSION'), 'gvisorWindowsRef': read('GVISOR_WINDOWS_REF')},
          open(os.path.join(out, 'payload', 'payload.json'), 'w'), indent=1)
PY
# The zip: runsc.exe, the image, the PowerShell wrapper and its README.
z="$out/zip/podman-portable-$version.zip"
st=$out/stage; mkdir -p "$st/lib"
mv "$out/runsc.exe" "$out/podman.erofs" "$st/"
cp "$here/zip/podman-engine.ps1" "$st/"; cp "$here/zip/start-engine.ps1" "$st/lib/"; cp "$here/zip/README.md" "$st/README.md"
cp "$here/LICENSE" "$here/NOTICE" "$st/"
(cd "$st" && zip -q -9 -r "$z" .)
rm -rf "$st"
ls -l "$out/payload" "$out/zip"
