# Runs inside the engine image (Podman + netavark of the engine) on real Linux: prints PROBE/DETAIL lines for the results file.
. /iso/c/lib.sh
PM="podman --cgroup-manager=cgroupfs --events-backend=file"
RUN="$PM run --cgroups=disabled"
d() { echo "$2" | while IFS= read -r l; do [ -n "$l" ] && echo "DETAIL $1 $l"; done; }
d info.engine.version "$(podman version 2>&1)"
d info.engine.netavark "$(netavark --version 2>&1)"
IMG=mirror.gcr.io/library/alpine:3.20
$PM pull -q $IMG >/dev/null 2>&1 || { IMG=docker.io/library/alpine:3.20; $PM pull -q $IMG >/dev/null 2>&1; }
for n in isoa isob; do $PM network create $n >/dev/null 2>&1; done
for n in isoa-i isob-i; do $PM network create --opt isolate=true $n >/dev/null 2>&1; done
srv=$(cat /iso/c/lib.sh /iso/c/net-server.sh); cli=$(cat /iso/c/lib.sh /iso/c/net-client.sh)
nc_case() {
  $PM rm -f -t 0 iso-srv >/dev/null 2>&1
  ra=; [ -n "$2" ] && ra="--network $2"; rb=; [ -n "$3" ] && rb="--network $3"
  $RUN -d --name iso-srv $ra --entrypoint sh $IMG -c "$srv" >/dev/null 2>&1
  ip=; for i in 1 2 3 4 5 6 7 8 9 10; do ip=$($PM exec iso-srv cat /tmp/ip 2>/dev/null); case "$ip" in *.*.*.*) break;; esac; ip=; sleep 2; done
  if [ -z "$ip" ]; then echo "PROBE $1 run-failed"; return; fi
  sleep 1
  out=$($RUN --rm $rb --entrypoint sh $IMG -c "$cli" sh "$ip" 2>&1)
  tok=$(echo "$out" | sed -n 's/^R conn \([^ ]*\).*/\1/p')
  echo "PROBE $1 ${tok:-run-failed}"
  d "$1" "server $ip: $out"
}
nc_case net.cross.default isoa isob
nc_case net.cross.isolate isoa-i isob-i
nc_case net.same-default-bridge '' ''
$PM rm -f -t 0 iso-srv >/dev/null 2>&1
