#!/usr/bin/env bash
# Upgrade test (ADR 0009), run as root on a fresh runner (see the upgrade-linux job): an unprivileged user installs and starts the
# previous release with a shared folder, makes an image, a volume and a stopped container, then runs this build's `upgrade`.
# Afterwards: one engine, the new version, the share and all data still there, the old version folder gone, the installed copies
# replaced. When this build is a release version above the old one, a running container first makes `start` refuse.
# Env: NEW (this build's launcher), OLD (the previous release's launcher), OLDV (its version, default v0.4.0)
set -u
: "${NEW:?}" "${OLD:?}"
failed=0
bad() { echo "upgrade: FAIL: $*"; failed=1; }
ok() { echo "upgrade: ok: $*"; }
step() { echo "upgrade: --- $*"; }
u=upg
img=mirror.gcr.io/library/alpine:3.20

sysctl -w kernel.apparmor_restrict_unprivileged_userns=0 >/dev/null || true
useradd -m -s /bin/bash "$u"
uid=$(id -u "$u")
install -d -o "$u" -g "$u" -m700 "/run/user/$uid"
home=/home/$u
bin=$home/.local/bin
share=$home/share
data=$home/.local/share/podman-portable
as() { sudo -u "$u" -H env -i HOME="$home" USER="$u" LOGNAME="$u" "XDG_RUNTIME_DIR=/run/user/$uid" "PATH=$bin:/usr/local/bin:/usr/bin:/bin" "$@"; }
engines() { pgrep -u "$uid" -fc '__serve'; }

# v0.4.0 has no --version; the old version is named by the caller.
oldv=${OLDV:-v0.4.0}; newv=$(as "$NEW" --version)
echo "upgrade: old $oldv, new $newv"
[ "$oldv" != "$newv" ] || bad "old and new report the same version"

step "previous release: install, start with a share, make data"
as install -d "$data"   # v0.4.0 writes installed.json before its folder exists
as "$OLD" install || bad "old install"
as install -d "$share"; echo marker | as tee "$share/marker.txt" >/dev/null
as "$OLD" start --share "$share" || bad "old start"
as "$bin/podman" run --rm -v upvol:/data "$img" sh -c 'echo kept > /data/f' || bad "volume and image"
as "$bin/podman" create --name upstopped "$img" echo hi >/dev/null || bad "create stopped container"
[ -d "$data/$oldv" ] || bad "old version folder $data/$oldv missing"

core() { echo "${1#v}" | sed 's/-.*//'; }
if [[ "$newv" =~ ^v[0-9]+\.[0-9]+\.[0-9]+ ]] && [ "$(core "$oldv")" != "$(core "$newv")" ] &&
   [ "$({ core "$oldv"; core "$newv"; } | sort -V | tail -1)" = "$(core "$newv")" ]; then
  step "a running container makes start from the newer exe refuse"
  as "$bin/podman" run -d --name uprun "$img" sleep 600 >/dev/null || bad "run uprun"
  out=$(as "$NEW" start 2>&1); rc=$?
  echo "$out"
  [ "$rc" != 0 ] || bad "start from the newer exe upgraded although a container runs"
  echo "$out" | grep -q 'uprun' && echo "$out" | grep -q 'upgrade' || bad "the refusal does not list the container and name upgrade"
  as "$NEW" status | grep -q "version $oldv" || bad "the old engine is not running after the refusal"
  as "$bin/podman" rm -f uprun >/dev/null
else
  echo "upgrade: SKIP refusal test: $newv is not a release version above $oldv"
fi

step "upgrade"
as "$NEW" upgrade || bad "upgrade"
[ "$(engines)" = 1 ] || bad "$(engines) supervisors, want 1"
as "$NEW" status | grep -q "version $newv" || bad "status does not show version $newv"
as "$bin/podman" run --rm -v "$share:/s:ro" "$img" cat /s/marker.txt | grep -q marker || bad "the share is not mounted"
as "$bin/podman" images --format '{{.Repository}}:{{.Tag}}' | grep -q 'alpine:3.20' || bad "image gone"
as "$bin/podman" volume ls --format '{{.Name}}' | grep -qx upvol || bad "volume gone"
as "$bin/podman" ps -a --format '{{.Names}}' | grep -qx upstopped || bad "stopped container gone"
[ "$(as "$bin/podman" run --rm -v upvol:/data "$img" cat /data/f)" = kept ] || bad "volume content gone"
[ ! -d "$data/$oldv" ] || bad "old version folder $oldv is still there"
[ -d "$data/$newv" ] || bad "new version folder missing"
[ "$(as "$bin/podman-portable" --version)" = "$newv" ] || bad "installed podman-portable is not $newv"
cmp -s "$NEW" "$bin/podman-portable" || bad "installed copy differs from the new build"
[ "$(as "$bin/podman" --version | head -1)" != "" ] || bad "installed podman does not run"
ok "upgraded $oldv to $newv"

step "stop and clean up"
as "$NEW" stop || bad "stop"
[ "$failed" = 0 ] && echo "upgrade: OK"
exit "$failed"
