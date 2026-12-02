R resolv "$(tr '\n' '|' < /etc/resolv.conf)"
o=$(nslookup mirror.gcr.io 2>&1); rc=$?
if [ $rc = 0 ]; then tok=resolved
else case "$o" in *"can't resolve"*|*NXDOMAIN*) tok=nxdomain;; *"timed out"*|*"no servers"*|*unreachable*) tok=timeout;; *) tok=rc$rc;; esac; fi
R dns "$tok rc=$rc $(echo "$o" | tr '\n' '|')"
o=$(nslookup -type=a mirror.gcr.io 2>&1); rc=$?
case "$o" in *"Address:"*"."*) if [ $rc = 0 ]; then tok=resolved; else tok=partial; fi;; *) tok=rc$rc;; esac
R dnsa "$tok rc=$rc $(echo "$o" | tr '
' '|')"
o=$(nslookup -type=aaaa mirror.gcr.io 2>&1); rc=$?
if [ $rc = 0 ]; then tok=resolved; else case "$o" in *SERVFAIL*) tok=servfail;; *NXDOMAIN*|*"can't find"*) tok=nxdomain;; *"timed out"*) tok=timeout;; *) tok=rc$rc;; esac; fi
R dnsaaaa "$tok rc=$rc $(echo "$o" | tr '
' '|')"
o=$(nc -z -w 5 1.1.1.1 443 2>&1); R tcp "rc=$? $o"
wget -q -T 5 -O- http://1.1.1.1 > /dev/null 2>&1; R ip "rc=$?"
