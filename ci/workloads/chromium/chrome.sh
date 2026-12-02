# Runs inside the playwright image; MODE (env) picks what to do. The share is mounted at /share.
CH=$(ls -d /ms-playwright/chromium-*/chrome-linux/chrome 2>/dev/null | head -1)
echo "CHROME $CH"
[ -n "$CH" ] || { echo "CHROME missing"; exit 90; }
PAGE=file:///share/chromium/page.html
# Thread count of the whole container, sampled in the background (max).
( max=0; while :; do n=$(grep -h '^Threads:' /proc/[0-9]*/status 2>/dev/null | awk '{s+=$2} END {print s+0}'); [ "$n" -gt "$max" ] && { max=$n; echo $max > /tmp/thr; }; sleep 0.2; done ) &
SAMPLER=$!
t0=$(date +%s%N)
case "$MODE" in
  dump)
    echo "SHM $(df -m /dev/shm | tail -1 | awk '{print $2}') MB"
    timeout 240 "$CH" --headless=new --no-sandbox --disable-gpu --dump-dom $PAGE > /tmp/dom.html 2> /tmp/err.txt; rc=$? ;;
  shot)
    rm -f /share/chromium/shot.png
    timeout 240 "$CH" --headless=new --no-sandbox --disable-gpu --screenshot=/share/chromium/shot.png --window-size=1024,768 $PAGE > /tmp/dom.html 2> /tmp/err.txt; rc=$? ;;
  nosandbox)
    # no --no-sandbox: as root (chrome refuses) and as the image's unprivileged user (needs user namespaces)
    timeout 120 "$CH" --headless=new --disable-gpu --dump-dom $PAGE > /tmp/dom.html 2> /tmp/err.txt; rc=$?
    echo "NOSANDBOX-ROOT rc $rc result $(grep -o 'RESULT [0-9]*' /tmp/dom.html | head -1)"
    grep -iE 'sandbox|root|namespace|fatal' /tmp/err.txt | head -3 | sed 's/^/NOSANDBOX-ROOT-ERR /'
    cp /share/chromium/page.html /tmp/page.html; chmod 644 /tmp/page.html
    if id pwuser >/dev/null 2>&1; then
      su pwuser -c "timeout 120 '$CH' --headless=new --disable-gpu --dump-dom file:///tmp/page.html > /tmp/dom2.html 2> /tmp/err2.txt"; rc=$?
      echo "NOSANDBOX-USER rc $rc result $(grep -o 'RESULT [0-9]*' /tmp/dom2.html | head -1)"
      grep -iE 'sandbox|namespace|fatal|error' /tmp/err2.txt | head -3 | sed 's/^/NOSANDBOX-USER-ERR /'
    else echo "NOSANDBOX-USER no pwuser in the image"; fi ;;
esac
t1=$(date +%s%N)
kill $SAMPLER 2>/dev/null
echo "MODE $MODE rc $rc ms $(( (t1 - t0) / 1000000 ))"
echo "THREADS max $(cat /tmp/thr 2>/dev/null || echo 0)"
echo "RESULT-LINE $(grep -o 'RESULT [0-9]*' /tmp/dom.html 2>/dev/null | head -1)"
echo "ERR-TAIL $(grep -v '^$' /tmp/err.txt 2>/dev/null | tail -3 | tr '\n' '|')"
