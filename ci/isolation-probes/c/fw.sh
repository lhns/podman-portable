nft list ruleset 2>&1 | sed 's/^/R nft /'
iptables-save 2>&1 | grep -v '^#' | sed 's/^/R ipt /'
