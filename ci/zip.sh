#!/usr/bin/env bash
# The zip asset: the launcher without an embedded payload (podman-portable.exe), the payload files beside it, license and notice.
# Same exe name, same engine as the single exe. Usage: zip.sh <launcher-lite.exe> <runsc.exe> <podman.erofs> <payload.json> <out.zip> <clients dir>
set -euo pipefail
lite=$1 runsc=$2 erofs=$3 json=$4 zipf=$5 clients=$6
here=$(cd "$(dirname "$0")/.." && pwd)
st=$(mktemp -d)
cp "$lite" "$st/podman-portable.exe"; cp "$runsc" "$st/runsc.exe"; cp "$erofs" "$st/podman.erofs"; cp "$json" "$st/payload.json"
mkdir "$st/clients"; cp "$clients"/*.exe "$st/clients/"
cp "$here/zip/README.md" "$st/README.md"; cp "$here/LICENSE" "$here/NOTICE" "$st/"
mkdir -p "$(dirname "$zipf")"; zipf=$(cd "$(dirname "$zipf")" && pwd)/$(basename "$zipf")
(cd "$st" && zip -q -9 -r "$zipf" .)
ls -l "$zipf"
