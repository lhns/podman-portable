# Every 30 s: check the previous 1 MB file, write a new one, count, fetch the web container by name.
mkdir -p /v
[ -f /v/count ] || echo 0 > /v/count
n=0
while true; do
  n=$((n + 1)); why=""
  if [ -f /v/data.sha ]; then
    ( cd /v && sha256sum -c data.sha >/dev/null 2>&1 ) || why="$why sha-mismatch"
  fi
  dd if=/dev/urandom of=/v/data.bin bs=1M count=1 2>/dev/null || why="$why write-failed"
  ( cd /v && sha256sum data.bin > data.sha ) || why="$why sha-failed"
  c=$(cat /v/count 2>/dev/null); echo $((c + 1)) > /v/count || why="$why count-failed"
  wget -q -T 10 -O /dev/null http://wl-soak-web/ || why="$why wget-failed"
  if [ -z "$why" ]; then echo "TICK $n ok"; else echo "TICK $n bad$why"; fi
  sleep 30
done
