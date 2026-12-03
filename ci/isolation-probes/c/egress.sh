o=$(curl -s -m 10 -o /dev/null -w '%{http_code}' https://mirror.gcr.io/v2/ 2>&1); rc=$?
if [ $rc = 0 ]; then R egress "reachable http=$o"; else R egress "blocked rc=$rc"; fi
