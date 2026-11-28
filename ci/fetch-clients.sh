#!/usr/bin/env bash
# Downloads the pinned stock clients of a platform (clients/CLIENTS, SHA-256 checked) and leaves podman and
# docker-compose (with .exe on Windows) in <outdir>. Usage: fetch-clients.sh windows|linux <outdir>
set -euo pipefail
os=$1 out=$2
here=$(cd "$(dirname "$0")/.." && pwd)
x=""; [ "$os" = windows ] && x=.exe
mkdir -p "$out"; tmp=$(mktemp -d)
grep -E "^$os " "$here/clients/CLIENTS" | while read -r _ name sha url; do
  f="$tmp/$name.dl"
  curl -fsSL --retry 3 -o "$f" "$url"
  echo "$sha  $f" | sha256sum -c -
  case "$os/$name" in
    windows/podman) unzip -q -j "$f" 'podman-*/usr/bin/podman.exe' -d "$tmp/p" && mv "$tmp/p/podman.exe" "$out/podman.exe" ;;
    linux/podman) tar -xzf "$f" -C "$tmp" bin/podman-remote-static-linux_amd64 && mv "$tmp/bin/podman-remote-static-linux_amd64" "$out/podman" ;;
    */compose) mv "$f" "$out/docker-compose$x" ;;
  esac
done
chmod +x "$out"/*
ls -l "$out"
