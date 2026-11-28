#!/usr/bin/env bash
# Builds the root image of the engine from the image pinned in engine/IMAGE (by digest): an erofs image for Windows and, with a
# second argument, a tar of the same tree for Linux (unpacked by the launcher; runsc there runs on a folder).
# Usage: build-image.sh <out.erofs> [out.tar]   (Ubuntu runner: needs sudo, podman, apt)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=$1
img=$(cat "$here/IMAGE")
sudo apt-get update -qq && sudo apt-get install -y -qq erofs-utils
podman pull -q "$img"
c=$(podman create "$img" sh)
sudo rm -rf /tmp/root && mkdir /tmp/root
podman export "$c" | sudo tar -x -C /tmp/root --numeric-owner --same-owner -p --xattrs --xattrs-include="*"
# Engine settings baked into the read-only image (the files of gvisor-windows' Linux harness).
sudo mkdir -p /tmp/root/etc/containers /tmp/root/run /tmp/root/tmp /tmp/root/var/lib/containers
sudo cp "$here/containers.conf" /tmp/root/etc/containers/containers.conf
sudo sed 's/^driver = .*/driver = "vfs"/' "$here/storage.conf" | sudo tee /tmp/root/etc/containers/storage.conf >/dev/null
# Short names resolve to docker.io (ADR 0005); the image's own 000-shortnames.conf aliases stay.
sudo mkdir -p /tmp/root/etc/containers/registries.conf.d
sudo cp "$here/50-podman-portable.conf" /tmp/root/etc/containers/registries.conf.d/50-podman-portable.conf
# Marker that makes Podman ask the gateway to expose published ports (libpod/networking_machine.go);
# the windows-nat gateway answers at gateway.containers.internal (10.0.2.2:80).
echo qemu | sudo tee /tmp/root/etc/containers/podman-machine >/dev/null
echo "10.0.2.2 gateway.containers.internal host.containers.internal" | sudo tee -a /tmp/root/etc/hosts >/dev/null
echo "nameserver 10.0.2.3" | sudo tee /tmp/root/etc/resolv.conf >/dev/null
sudo mkfs.erofs -b 4096 -T 0 "$out" /tmp/root >/dev/null
ls -l "$out"
if [ -n "${2:-}" ]; then
  sudo tar -c --numeric-owner --exclude=./dev/\* -C /tmp/root -f "$(realpath "$2")" .
  sudo chown "$(id -u):$(id -g)" "$2"
  ls -l "$2"
fi
