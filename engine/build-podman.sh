#!/usr/bin/env bash
# Runs inside the pinned engine image (build-image.sh mounts engine/ at /engine and an output folder at /out): builds the
# image's Podman again with engine/podman-sqlite-wal.patch (ADR 0018), engine/podman-stale-tempdirs.patch (ADR 0020) and
# engine/podman-device-nodes.patch (ADR 0021), the way the Fedora package built it, into /out/podman.
set -euo pipefail
tag=v$(podman --version | awk '{print $3}')
dnf install -y -q --setopt=install_weak_deps=False gcc git-core make pkgconf-pkg-config python3 curl tar gzip golang \
  glib2-devel glibc-static gpgme-devel libassuan-devel libgpg-error-devel libseccomp-devel libselinux-devel \
  shadow-utils-subid-devel sqlite-devel systemd-devel btrfs-progs-devel
export GOTOOLCHAIN=local GOFLAGS=-mod=vendor GOPATH=/tmp/gopath GOCACHE=/tmp/gocache
# The packaged binary says which Go built it; Fedora's go is used when it is that version, go.dev's otherwise.
want=$(go version -m /usr/bin/podman | awk 'NR==1 {print $2}')
have=$(go version | awk '{print $3}')
go version -m /usr/bin/podman | grep -v $'	dep	' || true
echo "packaged podman $tag built with $want; Fedora go is $have"
# Fedora's toolchain names its default experiments in the version (go1.27.3-X:nodwarf5): go.dev's release is go1.27.3,
# built here with GOEXPERIMENT set to them.
if [ "${want%%-X:*}" != "${have%%-X:*}" ]; then
  case $(uname -m) in x86_64) a=amd64 ;; aarch64) a=arm64 ;; *) echo "arch $(uname -m)"; exit 1 ;; esac
  curl -fsSL "https://go.dev/dl/${want%%-X:*}.linux-$a.tar.gz" | tar -xz -C /tmp
  export PATH=/tmp/go/bin:$PATH
  case $want in *-X:*) export GOEXPERIMENT=${want#*-X:} ;; esac
  go version; echo "GOEXPERIMENT=${GOEXPERIMENT:-}"
fi
git clone -q --depth 1 --branch "$tag" https://github.com/containers/podman /src
cd /src
commit=$(git rev-parse HEAD)
echo "$tag is commit $commit"
for p in /engine/podman-sqlite-wal.patch /engine/podman-stale-tempdirs.patch /engine/podman-device-nodes.patch; do
  git apply --check "$p"
  git apply "$p"
done
git diff --stat
python3 /engine/podman-buildinfo.py /usr/bin/podman /out/podman "$commit"
