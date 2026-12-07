# Runs in the playwright image: headless Firefox screenshots a data: URL whose JS (a hash loop, JIT-compiled) sets the page
# colour; node then reads the top-left pixel of the PNG and compares it with the same loop run in node. Root first, then pwuser.
FF=$(ls -d /ms-playwright/firefox-*/firefox/firefox 2>/dev/null | head -1)
echo "FIREFOX $FF"
[ -n "$FF" ] || { echo "FIREFOX missing"; exit 90; }
export HOME=/tmp MOZ_HEADLESS=1
cat > /tmp/ff.sh <<'SH'
export HOME=/tmp MOZ_HEADLESS=1
timeout 100 "$1" --headless --screenshot "$2" --window-size 800,600 "data:text/html,<script>var s=0;for(var i=1;i<=20000000;i++){s=Math.imul(s,31)+i|0}document.documentElement.style.background='rgb('+(s&255)+','+((s>>>8)&255)+','+((s>>>16)&255)+')'</script>"
SH
cat > /tmp/png.js <<'JS'
// First pixel of an 8-bit RGB/RGBA PNG (its row filter predicts from zeros there), against the expected colour.
const fs = require('fs'), zlib = require('zlib');
const b = fs.readFileSync(process.argv[2]);
let pos = 8, idat = [], ct = -1, bd = -1;
while (pos < b.length) {
  const len = b.readUInt32BE(pos), type = b.toString('ascii', pos + 4, pos + 8), d = b.subarray(pos + 8, pos + 8 + len);
  if (type === 'IHDR') { bd = d[8]; ct = d[9]; } else if (type === 'IDAT') idat.push(d);
  pos += 12 + len;
}
let s = 0; for (let i = 1; i <= 20000000; i++) s = Math.imul(s, 31) + i | 0;
const want = [s & 255, (s >>> 8) & 255, (s >>> 16) & 255];
const raw = zlib.inflateSync(Buffer.concat(idat));
const got = [raw[1], raw[2], raw[3]];
console.log('PIXEL got=' + got + ' want=' + want + ' depth=' + bd + ' colortype=' + ct + ' match=' + (bd === 8 && got.join() === want.join() ? 1 : 0));
JS
check() { # label png rc
  echo "$1 rc=$3"
  tail -n 3 /tmp/o-$1.txt 2>/dev/null | sed "s/^/$1-ERR /"
  if [ -s "$2" ]; then
    echo "PNG $1 $(wc -c <$2) $(od -An -tx1 -N8 $2 | tr -d ' ')"
    if command -v node >/dev/null; then node /tmp/png.js $2 2>&1 | sed "s/^/$1 /"; else echo "$1 no node for the pixel check"; fi
  else echo "PNG $1 none"; fi
}
t0=$(date +%s)
sh /tmp/ff.sh "$FF" /tmp/s-root.png >/tmp/o-ROOT.txt 2>&1
check ROOT /tmp/s-root.png $?
if ! [ -s /tmp/s-root.png ] && id pwuser >/dev/null 2>&1; then
  su pwuser -c "sh /tmp/ff.sh '$FF' /tmp/s-user.png" >/tmp/o-USER.txt 2>&1
  check USER /tmp/s-user.png $?
fi
echo "TOTAL $(( $(date +%s) - t0 )) s"
