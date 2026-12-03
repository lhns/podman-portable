# Starts 50 background sleeps in a subshell (a failed fork ends it) and counts how many started.
( for i in $(seq 50); do sleep 30 & echo "started $i"; done ) > /tmp/p 2>&1
echo "PIDS $(grep -c started /tmp/p) last: $(tail -1 /tmp/p)"
pkill sleep 2>/dev/null
