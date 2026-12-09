#!/usr/bin/env bash
# ADR 0018: first opens of Podman's state DB racing each other, natively on the runner (no gVisor), in the engine's own root
# (rootfs.tar, with the patched Podman). Each round removes the store and starts 8 `podman info` at once, all opening a new
# database; "upgrade" first creates it with the image's unpatched Podman (rollback journal), so the 8 convert it.
# Prints "WALRACE <variant> rounds R processes 8 locked N failed F journal <files>"; exit 1 if any process failed.
# Usage: wal-race.sh <rootfs.tar> <engine/IMAGE file> [rounds]
set -uo pipefail
tar=$1 image=$(cat "$2") rounds=${3:-30}
root=/tmp/walroot
sudo rm -rf $root && sudo mkdir -p $root && sudo tar -xf "$tar" -C $root
c=$(docker create "$image" sh) && sudo docker cp "$c:/usr/bin/podman" $root/usr/bin/podman.orig && docker rm "$c" >/dev/null
sudo mount -t proc proc $root/proc && sudo mount --rbind /sys $root/sys && sudo mount --rbind /dev $root/dev
sudo mount -t tmpfs tmpfs $root/run && sudo mount -t tmpfs tmpfs $root/tmp
trap 'sudo umount -R $root/proc $root/sys $root/dev $root/run $root/tmp 2>/dev/null || true' EXIT
in_root() { sudo chroot $root /usr/bin/env PATH=/usr/sbin:/usr/bin:/usr/libexec/podman STORAGE_DRIVER=vfs \
  CONTAINERS_STORAGE_CONF=/etc/containers/storage.conf "$@"; }
in_root podman --version; in_root podman.orig --version
bad=0
for variant in fresh upgrade; do
  locked=0 failed=0 journal=''
  for r in $(seq 1 "$rounds"); do
    sudo rm -rf $root/var/lib/containers/storage $root/run/containers $root/run/libpod
    [ $variant = upgrade ] && { in_root podman.orig info >/dev/null 2>&1 || echo "round $r: podman.orig info failed"; }
    pids=()
    for p in $(seq 1 8); do in_root podman info >/tmp/walrace.$p 2>&1 & pids+=($!); done
    for p in $(seq 1 8); do
      wait "${pids[$((p-1))]}"; rc=$?
      if [ $rc -ne 0 ]; then
        failed=$((failed+1))
        grep -q 'database is locked' /tmp/walrace.$p && locked=$((locked+1))
        [ $failed -le 3 ] && { echo "round $r process $p exit $rc:"; tail -3 /tmp/walrace.$p; }
      fi
    done
    [ "$r" = 1 ] && journal=$(sudo ls $root/var/lib/containers/storage | grep '^db.sql' | tr '\n' ' ')
  done
  echo "WALRACE $variant rounds $rounds processes 8 locked $locked failed $failed journal $journal"
  [ $failed -gt 0 ] && bad=1
done
exit $bad
