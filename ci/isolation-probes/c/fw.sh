if ! apk add -q nftables iptables >/tmp/apk.log 2>&1; then R apk fail; head -6 /tmp/apk.log | sed 's/^/R apklog /'; sed 's/^/R apklog resolv: /' /etc/resolv.conf; exit 0; fi
R apk ok
nft list ruleset 2>&1 | sed 's/^/R nft /'
iptables-save 2>&1 | grep -v '^#' | sed 's/^/R ipt /'
