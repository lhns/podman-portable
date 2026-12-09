# The gateway's port-forwarding API (gvisor-windows runsc/boot/network_winnat.go) at 10.0.2.2:80, called as a container would.
# args: expose <hostPort> <guestPort> | unexpose <hostPort> | get <path>; [srcPort] binds curl's source port.
# Prints R res <http code, 000 = no HTTP answer> rc=<curl rc> body=<first bytes>; the driver judges by the host-side effect.
op=$1; a=$2; b=$3; sp=$4
set -- -s -m 10 -o /tmp/b -w '%{http_code}'
[ -n "$sp" ] && set -- "$@" --local-port "$sp"
case $op in
  expose) code=$(curl "$@" -X POST -H 'Content-Type: application/json' -d "{\"local\":\"127.0.0.1:$a\",\"remote\":\":$b\",\"protocol\":\"tcp\"}" http://10.0.2.2/services/forwarder/expose 2>&1); rc=$?;;
  unexpose) code=$(curl "$@" -X POST -H 'Content-Type: application/json' -d "{\"local\":\"127.0.0.1:$a\",\"protocol\":\"tcp\"}" http://10.0.2.2/services/forwarder/unexpose 2>&1); rc=$?;;
  *) code=$(curl "$@" "http://10.0.2.2$a" 2>&1); rc=$?;;
esac
R res "${code:-000} rc=$rc body=$(head -c 160 /tmp/b 2>/dev/null | tr '\r\n' '  ')"
