if ! apk add -q nftables iptables >/tmp/apk.log 2>&1; then R apk "fail $(tail -1 /tmp/apk.log | cut -c1-100)"; exit 0; fi
R apk ok
nft list ruleset 2>&1 | sed 's/^/R nft /'
iptables-save 2>&1 | grep -v '^#' | sed 's/^/R ipt /'
