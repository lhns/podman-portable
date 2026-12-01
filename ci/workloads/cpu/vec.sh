# In gcc:14: what the guest advertises, then binaries built for AVX2 and AVX-512 (a correct sum, or SIGILL = exit 132 when
# the CPU feature is missing, are both clean; anything else is not). Each runs 16 threads to force context switches, so lost
# upper register state shows up as a wrong sum.
set -u
f=$(grep -m1 '^flags' /proc/cpuinfo)
for x in sse4_2 avx avx2 fma avx512f xsave xsaveopt; do case " $f " in *" $x "*) echo "GUEST $x yes";; *) echo "GUEST $x no";; esac; done
echo "GUEST cpus $(grep -c ^processor /proc/cpuinfo)"
cat >/tmp/v.c <<'EOF'
#include <immintrin.h>
#include <pthread.h>
#include <stdio.h>
#include <sched.h>
#define N 4096
static double sums[16];
static void *work(void *p) {
  long id = (long)p; double acc = 0;
  for (int r = 0; r < 2000; r++) {
#ifdef W512
    __m512d s = _mm512_setzero_pd();
    for (int i = 0; i < N; i += 8) { s = _mm512_add_pd(s, _mm512_set1_pd((double)(i + id))); if ((i & 1023) == 0) sched_yield(); }
    acc += _mm512_reduce_add_pd(s);
#else
    __m256d s = _mm256_setzero_pd();
    for (int i = 0; i < N; i += 4) { s = _mm256_add_pd(s, _mm256_set1_pd((double)(i + id))); if ((i & 1023) == 0) sched_yield(); }
    double t[4]; _mm256_storeu_pd(t, s); acc += t[0] + t[1] + t[2] + t[3];
#endif
  }
  sums[id] = acc; return 0;
}
int main(void) {
  pthread_t t[16];
  for (long i = 0; i < 16; i++) pthread_create(&t[i], 0, work, (void *)i);
  int bad = 0;
  for (long i = 0; i < 16; i++) {
    pthread_join(t[i], 0);
#ifdef W512
    const int L = 8;
#else
    const int L = 4;
#endif
    double want = 0; for (int j = 0; j < N; j += L) want += (double)L * (j + i); want *= 2000;
    if (sums[i] != want) { printf("thread %ld: %.0f want %.0f\n", i, sums[i], want); bad = 1; }
  }
  puts(bad ? "VEC WRONG" : "VEC OK");
  return bad;
}
EOF
gcc -O2 -mavx2 -mfma -pthread -o /tmp/v2 /tmp/v.c || { echo "BUILD avx2 failed"; exit 2; }
gcc -O2 -mavx512f -DW512 -pthread -o /tmp/v512 /tmp/v.c || { echo "BUILD avx512 failed"; exit 2; }
for b in v2 v512; do
  timeout 120 /tmp/$b; echo "RUN $b exit $?"
done
