# Runs in the deno image. MODE=serve: Deno.serve answering with a value computed per request; MODE=loop: a CPU loop, timed.
cat > /tmp/app.js <<'JS'
function work(n) { let s = 0; for (let i = 1; i <= n; i++) s = (s + i * 7) % 1000003; return s; }
if (Deno.env.get("MODE") === 'serve') {
  Deno.serve({ port: 3000, hostname: "0.0.0.0" }, () => new Response(`DENO sum=${work(20000000)} version=${Deno.version.deno}\n`));
} else {
  const t = Date.now();
  const sum = work(100000000);
  console.log(`LOOP sum=${sum} ms=${Date.now() - t} version=${Deno.version.deno}`);
}
JS
exec deno run --allow-net --allow-env=MODE /tmp/app.js
