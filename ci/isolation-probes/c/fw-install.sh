ok=; for i in 1 2 3; do apk add -q nftables iptables >/tmp/apk.log 2>&1 && ok=1 && break; sleep 3; done
if [ -n "$ok" ]; then R apk ok; else R apk fail; head -6 /tmp/apk.log | sed 's/^/R apklog /'; sed 's/^/R apklog resolv: /' /etc/resolv.conf; fi
