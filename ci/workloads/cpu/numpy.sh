# In python:3.12-slim: numpy with its bundled OpenBLAS, which picks a kernel by CPU (Haswell = AVX2, SkylakeX = AVX-512).
# The same seeded products with 1 thread and with 16 threads, and with the kernel forced to Prescott (SSE3 only), must agree.
set -u
pip install -q --disable-pip-version-check --root-user-action=ignore numpy==2.1.3 || { echo "NUMPY install failed"; exit 3; }
cat >/tmp/n.py <<'EOF'
import numpy as np
try:
    from numpy._core._multiarray_umath import __cpu_features__ as f
    print('NUMPY dispatch', ' '.join(k for k in ('AVX2', 'FMA3', 'AVX512F', 'AVX512_SKX') if f.get(k)))
except Exception as e:
    print('NUMPY dispatch unknown', e)
rng = np.random.default_rng(42)
a = rng.standard_normal((800, 800)); b = rng.standard_normal((800, 800))
s = 0.0
for _ in range(5):
    c = a @ b
    s += float(np.abs(c).sum())
inv = np.linalg.inv(a) @ a
print('NUMPY sum %.12e' % s)
print('NUMPY inv-err %.3e' % float(np.abs(inv - np.eye(800)).max()))
EOF
for v in "1 auto" "16 auto" "16 Prescott"; do
  set -- $v
  if [ "$2" = auto ]; then OPENBLAS_NUM_THREADS=$1 timeout 300 python /tmp/n.py; else OPENBLAS_NUM_THREADS=$1 OPENBLAS_CORETYPE=$2 timeout 300 python /tmp/n.py; fi
  echo "NUMPY run threads=$1 core=$2 exit $?"
done
