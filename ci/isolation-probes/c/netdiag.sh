R resolv "$(tr '\n' '|' < /etc/resolv.conf)"
o=$(nslookup mirror.gcr.io 2>&1); rc=$?
if [ $rc = 0 ]; then tok=resolved
else case "$o" in *"can't resolve"*|*NXDOMAIN*) tok=nxdomain;; *"timed out"*|*"no servers"*|*unreachable*) tok=timeout;; *) tok=rc$rc;; esac; fi
R dns "$tok rc=$rc $(echo "$o" | tr '\n' '|')"
wget -q -T 5 -O- http://1.1.1.1 > /dev/null 2>&1; R ip "rc=$?"
