# Runs in the Fedora image (its packages are built with -mtls-dialect=gnu2: TLS descriptors, gvisor-windows ADR 0076):
# the package manager, Python with threads and dlopen'd extension modules, and a few tools; prints one FEDORA line.
set -e
n=$(rpm -qa | wc -l)
dnf -y -q install python3 >/dev/null 2>&1 || true
py=$(python3 - <<'PY'
import threading, hashlib, sqlite3, ssl, json, zlib, decimal
out = []
def work(i):
    h = hashlib.sha256()
    for k in range(20000):
        h.update(b"%d" % (k * i))
    db = sqlite3.connect(":memory:")
    db.execute("create table t(x)")
    db.executemany("insert into t values (?)", [(k,) for k in range(2000)])
    s = db.execute("select sum(x) from t").fetchone()[0]
    out.append((h.hexdigest()[:8], s, len(zlib.compress(json.dumps(list(range(500))).encode())), str(decimal.Decimal(1) / 7)[:6]))
ts = [threading.Thread(target=work, args=(i,)) for i in range(1, 5)]
for t in ts: t.start()
for t in ts: t.join()
print("py ok threads=%d sum=%d ssl=%s" % (len(out), out[0][1], ssl.OPENSSL_VERSION.split()[0]))
PY
)
echo "FEDORA rpms=$n $py tar=$(tar --version | head -1 | awk '{print $NF}') sort=$(printf '3\n1\n2\n' | sort | tr -d '\n')"
