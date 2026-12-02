for i in $(seq 40); do sleep 30 & done 2>/dev/null
sleep 1
R n "$(ps | grep -c '[s]leep 30')"
kill $(jobs -p) 2>/dev/null
