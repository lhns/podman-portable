#!/usr/bin/env bash
# Probe (never merged): redroid 15 as a Podman container INSIDE the engine's sandbox, with gvisor-windows' android-probe
# scripts unchanged. Runs as the fresh user. Env: EXE PODMAN DOCKER P (gvisor-windows test/android-probe) OUT DBG
# (runsc debug-log dir) MIN (minutes to boot) EXTRA_RUN (extra podman run flags) NETNS (empty or a podman --network value)
set -u
: "${EXE:?}" "${PODMAN:?}" "${DOCKER:?}" "${P:?}" "${OUT:?}" "${DBG:?}"
MIN=${MIN:-8}
IMG=docker.io/redroid/redroid:15.0.0_64only-250627
RDARGS="androidboot.redroid_gpu_mode=guest androidboot.use_memfd=true"
APATH=/product/bin:/apex/com.android.runtime/bin:/apex/com.android.art/bin:/system_ext/bin:/system/bin:/system/xbin:/odm/bin:/vendor/bin:/vendor/xbin
mkdir -p "$OUT/inside" "$DBG" "$OUT/topo"
t() { echo "topology: $*"; }

t "start the engine"
"$EXE" start || { echo "end=engine start failed" > "$OUT/state.txt"; exit 0; }
st=$("$EXE" status); echo "$st"
line=$(echo "$st" | sed -n 's/^ *podman: *podman //p' | head -1)
"$PODMAN" $line || t "connection add failed"
export DOCKER_HOST=$(echo "$st" | sed -n 's/.*DOCKER_HOST=\(unix:[^ ]*\).*/\1/p' | head -1)
t "DOCKER_HOST=$DOCKER_HOST"
# a docker named docker for the scripts: the runner's own CLI over the engine socket
mkdir -p /tmp/shim; ln -sf "$DOCKER" /tmp/shim/docker; export PATH=/tmp/shim:$PATH

T="$OUT/topo"
{ "$PODMAN" version; "$PODMAN" info; } > "$T/podman-info.txt" 2>&1
grep -E "networkBackend|cgroupManager|cgroupVersion|ociRuntime|graphDriverName|rootless|name: (crun|runsc)|^ *path:" "$T/podman-info.txt" | head -30 > "$T/podman-info-key.txt"
cat "$T/podman-info-key.txt"
t "engine view: a privileged alpine"
"$PODMAN" run --rm --privileged mirror.gcr.io/library/alpine:3.20 sh -c 'uname -a; ls -l /dev/binder* /dev/hwbinder /dev/vndbinder /dev/binderfs /dev/loop* /dev/ashmem 2>&1; echo ---dev; ls -l /dev /dev/mapper; echo ---mount; mount; echo ---cgroup; cat /proc/self/cgroup; echo ---sys; ls /sys/fs/cgroup | head' > "$T/engine-view.txt" 2>&1
echo "=== engine-view"; cat "$T/engine-view.txt"
"$PODMAN" pull -q "$IMG" > "$T/pull.txt" 2>&1 || cat "$T/pull.txt"

mem() { # what the engine's processes hold (as ci/linux-test.sh)
  echo "topology: MEMORY $1"
  ps -u "$(id -u)" -o rss=,comm= --sort=-rss | head -6 | awk '{printf "topology: MEMORY   %-24s %6.0f MB\n", $2, $1/1024}'
  ps -u "$(id -u)" -o rss= | awk '{s+=$1} END {printf "topology: MEMORY total %.0f MB over %d processes of this user\n", s/1024, NR}'
}
"$PODMAN" images --format '{{.Repository}}:{{.Tag}} {{.Size}}' > "$T/image-size.txt" 2>&1; "$PODMAN" system df >> "$T/image-size.txt" 2>&1; cat "$T/image-size.txt"
mem "before podman run" | tee "$T/mem.txt"
if [ -n "${MKDEV:-}" ]; then # diagnosis: put the nodes a docker --privileged spec carries into the sandbox's own /dev
  t "mknod in the sandbox /dev"
  "$PODMAN" run --rm --privileged --pid host mirror.gcr.io/library/alpine:3.20 nsenter -t 1 -m -- sh -c 'mkdir -p /dev/mapper; mknod /dev/mapper/control c 10 236; n=0; while [ $n -lt 64 ]; do [ -e /dev/loop$n ] || mknod /dev/loop$n b 7 $n; n=$((n+1)); done; ls -l /dev/mapper /dev | head -90' 2>&1 | tee "$T/mknod.txt"
fi
t "egress of a plain bridge container (alpine) in the engine"
"$PODMAN" run --rm mirror.gcr.io/library/alpine:3.20 sh -c 'cat /etc/resolv.conf; ip addr; ip route; echo ---ping-gw; ping -c1 -W2 10.88.0.1; echo ---ping-ip; ping -c1 -W3 8.8.8.8; echo ---dns-8888; nslookup connectivitycheck.gstatic.com 8.8.8.8; echo ---dns-default; nslookup connectivitycheck.gstatic.com; echo ---http; wget -T6 -qS -O- http://connectivitycheck.gstatic.com/generate_204 2>&1 | head -5' 2>&1 | tee "$T/alpine-net.txt"
t "run redroid"
t0=$(date +%s); end=""
# 127.0.0.1:5555: the engine's bridge is inside the sandbox, so the host reaches adb only through a published port
if [ -n "${NETNS:-}" ]; then NETARGS="--network $NETNS"; else NETARGS="-p 127.0.0.1:5555:5555"; fi
"$PODMAN" run -d --name rd --privileged $NETARGS ${EXTRA_RUN:-} "$IMG" $RDARGS 2>&1 | tee "$OUT/run.txt"
"$PODMAN" inspect rd > "$T/inspect-rd.json" 2>&1
bash "$P/stream.sh" rd "$OUT/stream.txt" & ST=$!
while [ $(( $(date +%s) - t0 )) -lt $((MIN * 60)) ]; do
  docker inspect -f '{{.State.Running}}' rd 2>/dev/null | grep -q true || { end="container exited"; break; }
  if grep -q -a -m1 -e ' X reboot(' -e "reboot(2) refused in the sandbox's root PID namespace" "$DBG"/*boot* 2>/dev/null; then end="init reboot"; break; fi
  grep -q '^\[sys.boot_completed\]: \[1\]' "$OUT/stream.txt" 2>/dev/null && { end=BOOTED; break; }
  [ -z "${mid:-}" ] && [ $(( $(date +%s) - t0 )) -ge 120 ] && { mid=1; bash "$P/inside.sh" rd "$OUT/inside-mid" tombs & }
  sleep 2
done
python3 "$P/split.py" "$OUT/stream.txt" "$OUT/inside" || true
echo "end=${end:-timeout $MIN min} seconds=$(( $(date +%s) - t0 ))" | tee "$OUT/state.txt"

echo "=== inspect devices/mounts"; python3 -c "import json,sys; d=json.load(open('$T/inspect-rd.json'))[0]; print(json.dumps(d['HostConfig'].get('Devices')), len(d['Mounts']), d['HostConfig'].get('NetworkMode')); print(json.dumps(d['NetworkSettings'])[:600])" 2>&1
mem "after boot ($end)" | tee -a "$T/mem.txt"
t "topology facts from inside rd"
{
  docker exec -e PATH=$APATH rd /system/bin/sh -c 'ls -l /dev/binder* /dev/hwbinder /dev/vndbinder /dev/binderfs /dev/loop-control /dev/ashmem 2>&1; echo ---mount; cat /proc/mounts; echo ---cgroup; cat /proc/self/cgroup; echo ---caps; grep Cap /proc/self/status; echo ---ns; ls -l /proc/self/ns; echo ---net; ip addr 2>&1 | head -20; ip route 2>&1' 
} > "$T/rd-view.txt" 2>&1
"$PODMAN" ps -a > "$T/ps.txt" 2>&1

# media.sh reaches the container by ip; here only the published port works, so docker inspect's IP answer is shimmed for it
mkdir -p /tmp/shim-media
cat > /tmp/shim-media/docker <<SH
#!/bin/bash
case "\$*" in *IPAddress*) echo 127.0.0.1; exit 0;; esac
exec "$DOCKER" "\$@"
SH
chmod +x /tmp/shim-media/docker
# verify.sh runs a python listener on the bridge gateway of the host; that gateway is inside the sandbox, so its python3 - script
# runs in a host-network container of the engine instead
mkdir -p /tmp/shim-verify
cat > /tmp/shim-verify/python3 <<SH
#!/bin/bash
if [ "\$1" = - ]; then shift; exec "$DOCKER" run --rm -i --name vsrv --network host mirror.gcr.io/library/python:3-alpine python3 - "\$@"; fi
exec /usr/bin/python3 "\$@"
SH
chmod +x /tmp/shim-verify/python3

t "net diagnostics inside rd"
{
  docker exec -e PATH=$APATH rd /system/bin/sh -c 'echo "## resolv.conf"; cat /etc/resolv.conf 2>&1; echo "## ip rule"; ip rule 2>&1; echo "## ip -6 rule"; ip -6 rule 2>&1; echo "## ip route table all"; ip route show table all 2>&1; echo "## ip -6 route table all"; ip -6 route show table all 2>&1; echo "## ip addr"; ip addr 2>&1; echo "## getprop dns/net"; getprop | grep -i -e dns -e "net\." ; echo "## dumpsys connectivity"; timeout 20 dumpsys connectivity 2>&1 | head -150; echo "## dumpsys netd"; timeout 15 dumpsys netd 2>&1 | head -80; echo "## cmd connectivity"; timeout 10 cmd connectivity help 2>&1 | head -5; echo "## logcat netd/connectivity"; logcat -d -b all 2>&1 | grep -i -e netd -e ConnectivityService -e DnsResolver -e NetworkMonitor | head -80' 
} > "$T/rd-net.txt" 2>&1
head -c 14000 "$T/rd-net.txt"
bash "$P/inside.sh" rd "$OUT/inside"
PATH=/tmp/shim-media:$PATH bash "$P/media.sh" rd "$OUT/media" "$OUT/inside"
t "adb and published port"
{ echo "## podman port rd"; "$PODMAN" port rd 2>&1; echo "## ss -ltn"; ss -ltn 2>&1; echo "## media display.txt"; cat "$OUT/media/display.txt" 2>&1 | head -60; echo "## adb connect"; timeout 20 /tmp/scrcpy/adb connect 127.0.0.1:5555 2>&1; timeout 10 /tmp/scrcpy/adb devices -l 2>&1; } > "$T/adb.txt" 2>&1
cat "$T/adb.txt"
bash "$P/restart.sh" rd "$OUT/restart"
PATH=/tmp/shim-verify:$PATH bash "$P/verify.sh" rd "$OUT/inside"
docker rm -f vsrv >/dev/null 2>&1
docker logs rd > "$OUT/docker-logs.txt" 2>&1 || true
"$PODMAN" rm -f rd >/dev/null 2>&1 || true
kill $ST 2>/dev/null || true
t "stop the engine"
"$EXE" stop || true
exit 0
