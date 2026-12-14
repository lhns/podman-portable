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
# The root starts empty and takes files from the same pinned image (ADR 0008): the RPM hard-requires closure of podman plus a
# short always-kept list (engine/select-root.py), so Podman's own bytes are the image's. rpm runs inside the image; the files
# come from its exported tree.
dump=$(mktemp -d)
podman run --rm -v "$dump:/dump:Z" "$img" sh -c '
  rpm -qa --qf "%{NAME}\t%{SIZE}\n" > /dump/sizes.tsv
  : > /dump/requires.tsv; : > /dump/provides.tsv; : > /dump/files.tsv
  for p in $(rpm -qa --qf "%{NAME}\n"); do
    rpm -q --qf "[%{REQUIREFLAGS}\t%{REQUIRENAME}\n]" "$p" | awk -v p="$p" "{print p \"\t\" \$0}" >> /dump/requires.tsv
    rpm -q --qf "[%{PROVIDENAME}\n]" "$p" | awk -v p="$p" "{print p \"\t\" \$0}" >> /dump/provides.tsv
    rpm -ql "$p" | awk -v p="$p" "{print p \"\t\" \$0}" >> /dump/files.tsv
  done'
# Podman is built again inside the pinned image with engine/podman-*.patch (ADRs 0018, 0020) and the build settings of the
# packaged binary; build-podman.sh fails when the patch does not apply or the result differs in tags, libraries or version.
walbin=$(mktemp -d)
podman run --rm -v "$here:/engine:ro,Z" -v "$walbin:/out:Z" "$img" bash /engine/build-podman.sh
test -x "$walbin/podman"
c=$(podman create "$img" sh)
sudo rm -rf /tmp/stock /tmp/root && mkdir /tmp/stock /tmp/root
podman export "$c" | sudo tar -x -C /tmp/stock --numeric-owner --same-owner -p --xattrs --xattrs-include="*"
echo "stock image: $(sudo du -sb /tmp/stock | cut -f1) bytes"
sudo python3 "$here/select-root.py" "$dump" /tmp/stock "$dump/list" "${GITHUB_STEP_SUMMARY:-}"
sudo tar -c -C /tmp/stock --no-recursion --numeric-owner --xattrs --xattrs-include="*" -T "$dump/list" \
  | sudo tar -x -C /tmp/root --keep-directory-symlink --numeric-owner --same-owner -p --xattrs --xattrs-include="*"
sudo rm -rf /tmp/stock
# Top-level folders the engine and its mounts expect.
sudo mkdir -p /tmp/root/dev /tmp/root/proc /tmp/root/sys /tmp/root/root /tmp/root/mnt /tmp/root/home /tmp/root/opt /tmp/root/srv
# The patched Podman replaces the package's binary (same path, same libraries: checked by build-podman.sh).
sudo install -m755 -o root -g root "$walbin/podman" /tmp/root/usr/bin/podman
rm -rf "$walbin"
# Engine settings baked into the read-only image (the files of gvisor-windows' Linux harness).
sudo mkdir -p /tmp/root/etc/containers /tmp/root/run /tmp/root/tmp /tmp/root/var/lib/containers
sudo cp "$here/containers.conf" /tmp/root/etc/containers/containers.conf
# Also as the last drop-in: the image's /usr/share/containers/containers.conf.d/00-vendor.conf sets log_driver = "journald" and
# drop-ins override containers.conf, so `podman logs` of a container with the default driver was empty (there is no journal).
sudo install -D -m644 "$here/containers.conf" /tmp/root/etc/containers/containers.conf.d/99-podman-portable.conf
sudo sed 's/^driver = .*/driver = "vfs"/' "$here/storage.conf" | sudo tee /tmp/root/etc/containers/storage.conf >/dev/null
# Short names resolve to docker.io (ADR 0005); the image's own 000-shortnames.conf aliases stay.
sudo mkdir -p /tmp/root/etc/containers/registries.conf.d
sudo cp "$here/50-podman-portable.conf" /tmp/root/etc/containers/registries.conf.d/50-podman-portable.conf
# The healthcheck scheduler the engine starts beside the service (ADR 0011; Podman's own needs systemd).
sudo install -D -m755 "$here/healthcheck-loop.sh" /tmp/root/usr/local/bin/podman-healthcheck-loop
# Applies the user's config folder and the host CAs at every engine start (ADR 0022).
sudo install -D -m755 "$here/engine-config.sh" /tmp/root/usr/local/bin/podman-portable-config
# Starts the restart-policy containers once at engine start (podman-restart.service, which needs systemd).
sudo install -D -m755 "$here/restart-on-start.sh" /tmp/root/usr/local/bin/podman-restart-on-start
# Marker that makes Podman ask the gateway to expose published ports (libpod/networking_machine.go);
# the windows-nat gateway answers at gateway.containers.internal (10.0.2.2:80). The type hyperv also makes the API server
# translate Windows bind sources (C:\a\b, /c/a/b) to /mnt/c/a/b (pkg/specgen/winpath_linux.go), as for docker compose,
# which sends them untranslated (ADR 0010).
echo hyperv | sudo tee /tmp/root/etc/containers/podman-machine >/dev/null
echo "10.0.2.2 gateway.containers.internal host.containers.internal" | sudo tee -a /tmp/root/etc/hosts >/dev/null
echo "nameserver 10.0.2.3" | sudo tee /tmp/root/etc/resolv.conf >/dev/null
# Guards: the helpers start inside the root (with /proc and /dev of the runner), and every library of every ELF file is in it.
sudo mount -t proc proc /tmp/root/proc
sudo mount --rbind /dev /tmp/root/dev
trap 'sudo umount -R /tmp/root/dev /tmp/root/proc 2>/dev/null || true' EXIT
sudo chroot /tmp/root /usr/bin/env PATH=/usr/sbin:/usr/bin:/usr/libexec/podman:/usr/libexec sh -ec '
  podman --version
  conmon --version
  crun --version
  netavark --version
  aardvark-dns --version
  pasta --version
  git --version
  bash -n /usr/local/bin/podman-healthcheck-loop
  sh -n /usr/local/bin/podman-portable-config
  bash -n /usr/local/bin/podman-restart-on-start
  [ -e /usr/share/zoneinfo/UTC ] && [ -e /etc/ssl/certs ] && [ -e /etc/pki/tls ]
  [ -e /usr/libexec/podman/catatonit ] || [ -e /usr/bin/catatonit ] || { echo "no catatonit (run --init)"; exit 1; }'
sudo umount -R /tmp/root/dev /tmp/root/proc
sudo python3 "$here/check-root.py" /tmp/root
echo "engine root: $(sudo du -sb /tmp/root | cut -f1) bytes"
sudo mkfs.erofs -b 4096 -T 0 "$out" /tmp/root >/dev/null
ls -l "$out"
if [ -n "${2:-}" ]; then
  sudo tar -c --numeric-owner --exclude=./dev/\* -C /tmp/root -f "$(realpath "$2")" .
  sudo chown "$(id -u):$(id -g)" "$2"
  ls -l "$2"
fi
