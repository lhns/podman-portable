# args: host names to try ("gw" = the default gateway); prints R <host> api|no-api [rc]
gw=$(awk 'NR>1&&$2=="00000000"{print $3;exit}' /proc/net/route 2>/dev/null)
if [ -n "$gw" ]; then gw=$(printf '%d.%d.%d.%d' $((0x$(echo $gw|cut -c7-8))) $((0x$(echo $gw|cut -c5-6))) $((0x$(echo $gw|cut -c3-4))) $((0x$(echo $gw|cut -c1-2)))); fi
for h in "$@"; do
  if [ "$h" = gw ]; then t=$gw; else t=$h; fi
  if [ -z "$t" ]; then R "$h" "no-api no-gateway"; continue; fi
  b=$(curl -s -m 5 "http://$t:8888/_ping" 2>&1); rc=$?
  if [ "$b" = OK ]; then R "$h" "api $t"; else R "$h" "no-api rc=$rc $t"; fi
done
