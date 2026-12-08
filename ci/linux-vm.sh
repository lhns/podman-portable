#!/usr/bin/env bash
# Boots the latest Fedora Cloud image (SELinux enforcing) on the runner (KVM when /dev/kvm is writable, else slow software
# emulation, TCG) and runs ci/linux-vm-guest.sh in it as an unprivileged user.
# Usage: linux-vm.sh <launcher>        Output: $OUT (default ./vm-out): console.log, guest.log, summary.txt
set -euo pipefail
exe=$(realpath "$1"); here=$(cd "$(dirname "$0")" && pwd)
out=${OUT:-$PWD/vm-out}; mkdir -p "$out"; cd "$out"
sudo apt-get update -qq && sudo apt-get install -y -qq qemu-system-x86 cloud-image-utils
echo 'KERNEL=="kvm", GROUP="kvm", MODE="0666", OPTIONS+="static_node=kvm"' | sudo tee /etc/udev/rules.d/99-kvm4all.rules >/dev/null
sudo udevadm control --reload-rules && sudo udevadm trigger --name-match=kvm || true
# Standard runners have no /dev/kvm (no nested virtualization): fall back to QEMU's software emulation, which is slow.
if [ -w /dev/kvm ]; then accel="-enable-kvm -cpu host"; echo "fedora: KVM"; else accel="-accel tcg,thread=multi -cpu max"; echo "fedora: no /dev/kvm, software emulation (TCG)"; fi

base=https://dl.fedoraproject.org/pub/fedora/linux/releases
rel=$(curl -fsSL "$base/" | grep -oE 'href="[0-9]+/"' | grep -oE '[0-9]+' | sort -n | tail -1)
dir=$base/$rel/Cloud/x86_64/images
list=$(curl -fsSL "$dir/")
img=$(echo "$list" | grep -oE 'Fedora-Cloud-Base-Generic-[^"<]*\.x86_64\.qcow2' | head -1)
sum=$(echo "$list" | grep -oE 'Fedora-Cloud-[^"<]*-x86_64-CHECKSUM' | head -1)
echo "fedora: release $rel, image $img"
curl -fsSLO "$dir/$img" -O "$dir/$sum"
sha256sum -c --ignore-missing "$sum"
qemu-img resize "$img" 12G

ssh-keygen -q -t ed25519 -N '' -f key
cat > user-data <<UD
#cloud-config
ssh_authorized_keys: [$(cat key.pub | sed 's/.*/"&"/')]
users:
  - default
  - {name: ci, shell: /bin/bash, ssh_authorized_keys: [$(cat key.pub | sed 's/.*/"&"/')]}
UD
echo 'instance-id: ci' > meta-data
cloud-localds seed.iso user-data meta-data
qemu-system-x86_64 $accel -m 5G -smp 4 -display none -serial file:console.log \
  -drive file="$img",if=virtio -drive file=seed.iso,if=virtio,format=raw \
  -nic user,hostfwd=tcp:127.0.0.1:2222-:22 -daemonize -pidfile qemu.pid
ssh_() { ssh -i key -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 "$@"; }
for i in $(seq 1 240); do ssh_ ci@127.0.0.1 true 2>/dev/null && break; sleep 5; done
ssh_ ci@127.0.0.1 true
scp_() { scp -i key -P 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "$@"; }
scp_ "$exe" ci@127.0.0.1:podman-portable
scp_ "$here/linux-vm-guest.sh" ci@127.0.0.1:guest.sh
rc=0
ssh_ ci@127.0.0.1 'chmod +x podman-portable && bash guest.sh' > guest.log 2>&1 || rc=$?
cat guest.log
# What SELinux denied, as the admin user of the image (the test user has no sudo).
ssh_ fedora@127.0.0.1 'echo "getenforce: $(getenforce)"; sudo ausearch -m avc,user_avc -ts boot 2>&1 | tail -30' 2>&1 | tee avc.log || true
grep -E '^guest: (KERNEL|RESULT)' guest.log | sed 's/^guest: //' > summary.txt || true
echo "fedora $rel: $(grep -c . summary.txt) summary lines, test exit $rc" | tee -a summary.txt
ssh_ fedora@127.0.0.1 'sudo poweroff' || true
exit "$rc"
