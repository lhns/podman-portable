# $1: server ip
o=
for i in 1 2; do o=$(echo x | timeout 8 nc -w 3 "$1" 8080 2>&1); case "$o" in *hi*) break;; esac; sleep 1; done
case "$o" in *hi*) R conn reachable;; *) R conn "blocked $(echo $o | cut -c1-80)";; esac
