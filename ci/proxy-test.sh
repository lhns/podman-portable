#!/usr/bin/env bash
# Runs as the fresh unprivileged CI user after ci/proxy-setup.sh (see the proxy-linux job in ci.yml): the engine sits behind an
# intercepting HTTP proxy with direct web access blocked, next to a local TLS registry with its own CA. One
# "PROXY <name> PASS|FAIL" line per check (INFO for report-only ones) in $OUT/proxy.txt; ci/proxy-table.py gates on it.
# Controls pass on any build and prove the setup; feature rows need the engine to get the launcher's proxy variables and the
# config folder (<data>/config/containers, config/ca): they fail on a build without it; guards pass either way.
# Env: EXE (podman-portable) PX (work folder of proxy-setup.sh) OUT (results folder)
set -u
: "${EXE:?}" "${PX:?}" "${OUT:?}"
ip=$(cat "$PX/ip.txt")
certs=$PX/certs work=$PX/work log=$PX/work/proxy.log
bb=docker.io/library/busybox:1.36
reg=$ip:5443
mkdir -p "$OUT"; : > "$OUT/proxy.txt"
row() { # name rc [detail]: rc 0 passes
  echo "PROXY $1 $([ "$2" = 0 ] && echo PASS || echo FAIL) ${3:-}" | sed 's/ *$//' | tee -a "$OUT/proxy.txt"
}

# The user's environment: the engine gets it from the launcher at its start. The registry is reached directly (NO_PROXY).
proxy=http://$ip:3128
export HTTP_PROXY=$proxy HTTPS_PROXY=$proxy NO_PROXY=$ip

# A client call without the proxy variables, so the rows show what the engine's own environment gives (Podman applies
# http_proxy on the server); client-with-proxy-env covers a client that has them. Output in $o, exit code in $rc.
pod() {
  o=$(env -u HTTP_PROXY -u HTTPS_PROXY -u NO_PROXY -u http_proxy -u https_proxy -u no_proxy "$EXE" podman "$@" 2>&1); rc=$?
  echo "--- podman $* (exit $rc)"; echo "$o"
}
# Lines the proxy logged after the first $1 lines.
since() { tail -n +"$(($1 + 1))" "$log"; }

# Configuration the engine reads: its CA folder (trusts the interception CA for everything), certs.d (<host>_<port> means
# <host>:<port>) and the mirror. The proxy CA is not in the host's bundle, so the folder is what is tested.
data=${XDG_DATA_HOME:-$HOME/.local/share}/podman-portable/instances/default
conf=$data/config/containers
mkdir -p "$data/config/ca" "$conf/certs.d/${ip}_5443" "$conf/registries.conf.d"
cp "$certs/proxy-ca.crt" "$data/config/ca/proxy-ca.crt"
cp "$certs/registry-ca.crt" "$conf/certs.d/${ip}_5443/ca.crt"
cat > "$conf/registries.conf.d/60-ci-mirror.conf" <<CONF
[[registry]]
prefix = "mirror.invalid"
location = "mirror.invalid"

[[registry.mirror]]
location = "$reg/mirror"
CONF

echo "proxy-test: user $(id -un), data folder $data, host $ip"
"$EXE" start; echo "proxy-test: start exit $?"

# Controls
code=$(curl -s -m 30 -o /dev/null -w '%{http_code}' -x "$proxy" http://example.com); [ "$code" = 200 ]; row ctl-proxy-from-host $? "http $code"
code=$(curl -s -m 30 --noproxy '*' --cacert "$certs/registry-ca.crt" -o /dev/null -w '%{http_code}' "https://$reg/v2/"); [ "$code" = 200 ]; row ctl-registry-tls $? "http $code"
pod load -i "$work/busybox.tar"
pod image exists $bb; row seed $rc
pod run --rm --http-proxy=false $bb wget -T 10 -q -O /dev/null http://example.com; [ "$rc" != 0 ]; row ctl-direct-blocked $? "exit $rc"

# Feature rows
n=$(wc -l < "$log")
pod pull docker.io/library/alpine:3.20
since "$n" | grep -q '^CONNECT registry-1\.docker\.io'; seen=$?
[ "$rc" = 0 ] && [ "$seen" = 0 ]; row pull-dockerio $? "exit $rc, proxy saw registry-1.docker.io: $([ $seen = 0 ] && echo true || echo false)"

ci=$reg/ci/busybox:1 ok=0
pod tag $bb "$ci"; [ "$rc" = 0 ] || ok=1
pod push "$ci"; [ "$rc" = 0 ] || ok=1
pod rmi "$ci"; [ "$rc" = 0 ] || ok=1
pod pull "$ci"; [ "$rc" = 0 ] || ok=1
row registry-push-pull $ok

mi=$reg/mirror/ci/busybox:1 ok=0
pod tag $bb "$mi"; [ "$rc" = 0 ] || ok=1
pod push "$mi"; [ "$rc" = 0 ] || ok=1
pod pull mirror.invalid/ci/busybox:1; [ "$rc" = 0 ] || ok=1
row mirror $ok

pod run --rm $bb env
[ "$rc" = 0 ] && echo "$o" | grep -qi '^http_proxy=' && echo "$o" | grep -qi '^no_proxy=.*10\.0\.2\.2'; row container-proxy-env $?

n=$(wc -l < "$log")
pod run --rm $bb wget -T 20 -q -O /dev/null http://example.com
since "$n" | grep -q '^GET http://example\.com'; seen=$?
[ "$rc" = 0 ] && [ "$seen" = 0 ]; row container-fetch $? "exit $rc, proxy saw the request: $([ $seen = 0 ] && echo true || echo false)"

# In the user's home: $work belongs to the runner user (green run 49185744875 failed with "context must be a directory").
bdir=$HOME/proxy-build; mkdir -p "$bdir"
printf 'FROM %s\nRUN env | grep -i _proxy\n' "$bb" > "$bdir/Containerfile"
pod build --no-cache --pull=never -t ci-build "$bdir"
[ "$rc" = 0 ] && echo "$o" | grep -qF "$ip:3128"; row build-run-proxy $? "exit $rc"

# The engine restarts with the same environment; the config folder is applied again.
"$EXE" stop
"$EXE" start; ok=$?
pod rmi mirror.invalid/ci/busybox:1; [ "$rc" = 0 ] || ok=1
pod pull mirror.invalid/ci/busybox:1; [ "$rc" = 0 ] || ok=1
pod rmi "$ci"; [ "$rc" = 0 ] || ok=1
pod pull "$ci"; [ "$rc" = 0 ] || ok=1
row restart $ok

# Guard: the published port is reached without the proxy.
pod run -d --name pub -p 18080:8080 $bb httpd -f -p 8080 -h /etc
ok=1
if [ "$rc" = 0 ]; then
  for _ in $(seq 10); do
    body=$(curl -s -m 10 --noproxy '*' http://127.0.0.1:18080/hostname) && [ -n "$body" ] && { ok=0; break; }
    sleep 2
  done
fi
row publish-with-proxy $ok
pod rm -f pub

# Guard: a client whose own environment has the proxy (as a user's has) still reaches the engine and runs a container.
o2=$("$EXE" podman run --rm $bb echo client-ok 2>&1); rc2=$?; echo "$o2"
[ "$rc2" = 0 ] && echo "$o2" | grep -q client-ok; row client-with-proxy-env $? "exit $rc2"

# Info: Docker clients get no engine environment.
d=$("$EXE" docker run --rm $bb env 2>&1 | grep -i proxy | tr '\n' ' ')
echo "PROXY info-docker-run-env INFO $d" | tee -a "$OUT/proxy.txt"

"$EXE" stop
