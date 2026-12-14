#!/usr/bin/env bash
# Admin part of the proxy-linux job (ci/proxy-test.sh is the user part), run as the runner user with sudo rights, after the
# fresh user `ci` exists: certificates, an intercepting HTTP proxy and a TLS registry on the primary IP (as the runner user,
# so that the block of the user's web traffic does not touch them), and the block of ci's direct TCP 80 and 443.
# Env: TOOL (built proxytest), PX (work folder, default /opt/px). Writes $PX/ip.txt.
set -euxo pipefail
: "${TOOL:?}"
PX=${PX:-/opt/px}
sudo install -d -m755 -o "$(id -un)" "$PX" "$PX/bin" "$PX/certs" "$PX/work"
sudo install -d -m777 "$PX/out"
install -m755 "$TOOL" "$PX/bin/proxytest"
# Not loopback: the engine cannot reach the host's 127.0.0.1.
ip=$(ip route get 1.1.1.1 | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -1)
[ -n "$ip" ]
echo -n "$ip" > "$PX/ip.txt"
"$PX/bin/proxytest" certs "$PX/certs" "$ip"
# Seed image for the engine, which cannot pull before the checks have made pulling work (direct egress is still open here).
"$PX/bin/proxytest" save docker.io/library/busybox:1.36 "$PX/work/busybox.tar"
: > "$PX/work/proxy.log"
nohup "$PX/bin/proxytest" proxy -listen "$ip:3128" -ca "$PX/certs" -log "$PX/work/proxy.log" > "$PX/work/proxy.err" 2>&1 < /dev/null &
nohup "$PX/bin/proxytest" registry -listen "$ip:5443" -cert "$PX/certs/registry.crt" -key "$PX/certs/registry.key" > "$PX/work/registry.err" 2>&1 < /dev/null &
for port in 3128 5443; do
  for _ in $(seq 30); do (exec 3<>"/dev/tcp/$ip/$port") 2>/dev/null && break; sleep 1; done
  (exec 3<>"/dev/tcp/$ip/$port") 2>/dev/null || { cat "$PX"/work/*.err; echo "nothing listens on $ip:$port"; exit 1; }
done
# The rootless engine dials as ci. Only the web ports: the proxy (3128) and the registry (5443) stay reachable.
sudo iptables -I OUTPUT -m owner --uid-owner ci -p tcp -m multiport --dports 80,443 -j REJECT
sudo ip6tables -I OUTPUT -m owner --uid-owner ci -p tcp -m multiport --dports 80,443 -j REJECT || echo "no ip6tables"
sudo chmod -R a+rX "$PX"
