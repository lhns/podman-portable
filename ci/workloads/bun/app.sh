# Runs in the bun image. MODE=serve: Bun.serve answering with a value computed per request; MODE=loop: a CPU loop, timed.
cat > /tmp/app.js <<'JS'
function work(n) { let s = 0; for (let i = 1; i <= n; i++) s = (s + i * 7) % 1000003; return s; }
if (process.env.MODE === 'serve') {
  // PID 1 without a handler ignores SIGTERM on Linux (round 1: stock Docker killed it after 20 s), so stop needs one.
  process.on('SIGTERM', () => process.exit(0));
  Bun.serve({ port: 3000, hostname: '0.0.0.0', fetch() { return new Response(`BUN sum=${work(20000000)} version=${Bun.version}\n`); } });
} else {
  const t = Date.now();
  const sum = work(100000000);
  console.log(`LOOP sum=${sum} ms=${Date.now() - t} version=${Bun.version}`);
}
JS
exec bun /tmp/app.js
