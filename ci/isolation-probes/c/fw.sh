nft list ruleset 2>&1 | sed 's/^/R nft /'
iptables-save 2>&1 | grep -v '^#' | sed 's/^/R ipt /'
R net "ip_forward: $(sysctl net.ipv4.ip_forward 2>&1)"
ip -4 route 2>&1 | sed 's/^/R net route: /'
ip -4 addr 2>&1 | sed 's/^/R net addr: /'
