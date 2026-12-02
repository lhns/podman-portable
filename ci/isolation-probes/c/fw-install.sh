if apk add -q nftables iptables >/tmp/apk.log 2>&1; then R apk ok; else R apk fail; head -6 /tmp/apk.log | sed 's/^/R apklog /'; sed 's/^/R apklog resolv: /' /etc/resolv.conf; fi
