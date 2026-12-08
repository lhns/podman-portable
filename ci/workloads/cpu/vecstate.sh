# In gcc:14: which upper vector state survives which transition (gvisor-windows node platform-fxsave-avx-state-lost).
# Registers are loaded with known patterns, one transition runs, and they are stored again, all in one asm block, so no
# compiler or libc code runs in between. Classes: xmm (low 128 bits of 0-15), ymm-high (bits 128-255 of 0-15), and with
# AVX-512: zmm-high (bits 256-511 of 0-15), zmm16-31, opmask k0-k7. Transitions: a raw syscall (getppid), a signal handler
# return (tgkill to itself; the handler loads other patterns), a sleep (nanosleep, the thread is descheduled), a busy loop
# preempted by 2 x CPUs clobbering threads, the same busy loop under a 1 ms SIGALRM whose handler clobbers (asynchronous
# signals), and fork (child and parent both checked). The ISA is chosen from native CPUID and XCR0 (what the guest really
# gets), not /proc/cpuinfo. Lines: "VECSTATE <isa> <transition> <class> lost <n>/<iterations>".
set -u
H=/tmp/regs.h; : >$H
l() { printf '%s' "$1" >>$H; }
l '#define LOAD_Y '; for i in $(seq 0 15); do l "\"vmovdqu $((i*64))(%[in]), %%ymm$i\\n\\t\" "; done; echo >>$H
l '#define STORE_Y '; for i in $(seq 0 15); do l "\"vmovdqu %%ymm$i, $((i*64))(%[out])\\n\\t\" "; done; echo >>$H
l '#define CLOB_Y '; for i in $(seq 0 15); do l "\"xmm$i\""; [ $i -lt 15 ] && l ', '; done; echo >>$H
l '#define LOAD_Z '; for i in $(seq 0 31); do l "\"vmovdqu64 $((i*64))(%[in]), %%zmm$i\\n\\t\" "; done
for i in $(seq 0 7); do l "\"kmovw $((2048+i*2))(%[in]), %%k$i\\n\\t\" "; done; echo >>$H
l '#define STORE_Z '; for i in $(seq 0 31); do l "\"vmovdqu64 %%zmm$i, $((i*64))(%[out])\\n\\t\" "; done
for i in $(seq 0 7); do l "\"kmovw %%k$i, $((2048+i*2))(%[out])\\n\\t\" "; done; echo >>$H
l '#define CLOB_Z '; for i in $(seq 0 31); do l "\"xmm$i\", "; done; for i in $(seq 0 7); do l "\"k$i\""; [ $i -lt 7 ] && l ', '; done; echo >>$H
cat >/tmp/vs.c <<'EOF'
#define _GNU_SOURCE
#include <cpuid.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/syscall.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include "/tmp/regs.h"
#define TA_Y __attribute__((target("avx2")))
#define TA_Z __attribute__((target("avx512f")))
static uint8_t pat[2048 + 16] __attribute__((aligned(64)));
static uint8_t clob[2048 + 16] __attribute__((aligned(64)));
static uint8_t out[2048 + 16] __attribute__((aligned(64)));
static long nr, pid, tid, sig = SIGUSR1, spin = 50000000, ret;
static struct timespec ts = {0, 5000000};
#define TR_SYSCALL "mov %[nr], %%rax\n\tsyscall\n\t"
#define TR_SIGNAL "mov %[nr], %%rax\n\tmov %[pid], %%rdi\n\tmov %[tid], %%rsi\n\tmov %[sig], %%rdx\n\tsyscall\n\t"
#define TR_SLEEP "mov %[nr], %%rax\n\tlea %[ts], %%rdi\n\txor %%esi, %%esi\n\tsyscall\n\t"
#define TR_SPIN "mov %[n], %%rcx\n1:\n\tdec %%rcx\n\tjnz 1b\n\t"
#define TR_FORK "mov %[nr], %%rax\n\tsyscall\n\tmov %%rax, %[ret]\n\t"
#define OPS : [ret] "=m"(ret) : [in] "r"(pat), [out] "r"(out), [nr] "m"(nr), [pid] "m"(pid), [tid] "m"(tid), [sig] "m"(sig), \
  [ts] "m"(ts), [n] "m"(spin) : "rax", "rcx", "rdx", "rsi", "rdi", "r11", "memory", "cc"
#define DEF(I, name, TR) static void TA_##I I##_##name(void) { __asm__ volatile(LOAD_##I TR STORE_##I OPS, CLOB_##I); }
DEF(Y, syscall, TR_SYSCALL) DEF(Y, signal, TR_SIGNAL) DEF(Y, sleep, TR_SLEEP) DEF(Y, spin, TR_SPIN) DEF(Y, fork, TR_FORK)
DEF(Z, syscall, TR_SYSCALL) DEF(Z, signal, TR_SIGNAL) DEF(Z, sleep, TR_SLEEP) DEF(Z, spin, TR_SPIN) DEF(Z, fork, TR_FORK)
/* Handlers and clobbering threads load the inverted patterns. */
static void TA_Y hY(int s) { (void)s; __asm__ volatile(LOAD_Y :: [in] "r"(clob) : CLOB_Y); }
static void TA_Z hZ(int s) { (void)s; __asm__ volatile(LOAD_Z :: [in] "r"(clob) : CLOB_Z); }
static void TA_Y cY(void) { __asm__ volatile(LOAD_Y "mov $20000, %%ecx\n2:\n\tdec %%ecx\n\tjnz 2b\n\t" :: [in] "r"(clob) : "rcx", "cc", CLOB_Y); }
static void TA_Z cZ(void) { __asm__ volatile(LOAD_Z "mov $20000, %%ecx\n2:\n\tdec %%ecx\n\tjnz 2b\n\t" :: [in] "r"(clob) : "rcx", "cc", CLOB_Z); }
static volatile int stop, zmode;
static void *clobber(void *a) { (void)a; while (!stop) { if (zmode) cZ(); else cY(); } return 0; }
enum { XMM, YMMH, ZMMH, Z16, KM, NC };
static const char *cname[NC] = {"xmm", "ymm-high", "zmm-high", "zmm16-31", "opmask"};
static int diff(int r, int lo, int hi) { return memcmp(out + r * 64 + lo, pat + r * 64 + lo, hi - lo) != 0; }
static unsigned lostmask(int z) {
  unsigned m = 0;
  for (int r = 0; r < 16; r++) {
    if (diff(r, 0, 16)) m |= 1 << XMM;
    if (diff(r, 16, 32)) m |= 1 << YMMH;
    if (z && diff(r, 32, 64)) m |= 1 << ZMMH;
  }
  if (z) {
    for (int r = 16; r < 32; r++) if (diff(r, 0, 64)) m |= 1 << Z16;
    if (memcmp(out + 2048, pat + 2048, 16)) m |= 1 << KM;
  }
  return m;
}
static void report(const char *isa, const char *tr, int z, int lost[NC], int iters) {
  for (int c = 0; c < NC; c++)
    if (c <= YMMH || z) printf("VECSTATE %s %s %s lost %d/%d\n", isa, tr, cname[c], lost[c], iters);
}
static void run(int z) {
  const char *isa = z ? "avx512" : "avx2";
  void (*f[5])(void) = {Y_syscall, Y_signal, Y_sleep, Y_spin, Y_fork};
  void (*g[5])(void) = {Z_syscall, Z_signal, Z_sleep, Z_spin, Z_fork};
  void (**fn)(void) = z ? g : f;
  struct sigaction sa = {0};
  sa.sa_handler = z ? hZ : hY;
  sigaction(SIGUSR1, &sa, 0); sigaction(SIGALRM, &sa, 0);
  zmode = z;
  const char *names[] = {"syscall", "signal", "sleep", "preempt", "async-signal", "fork-parent", "fork-child"};
  long nrs[] = {SYS_getppid, SYS_tgkill, SYS_nanosleep, 0, 0, SYS_fork};
  int iters[] = {500, 500, 50, 20, 20, 50};
  long ncpu = sysconf(_SC_NPROCESSORS_ONLN);
  for (int t = 0; t < 6; t++) {
    int lost[NC] = {0}, lostc[NC] = {0};
    pthread_t th[64]; int nth = 0;
    if (t == 3 || t == 4) { stop = 0; for (; nth < 2 * ncpu && nth < 64; nth++) pthread_create(&th[nth], 0, clobber, 0); }
    if (t == 4) { struct itimerval it = {{0, 1000}, {0, 1000}}; setitimer(ITIMER_REAL, &it, 0); }
    for (int i = 0; i < iters[t]; i++) {
      nr = nrs[t]; memset(out, 0, sizeof out);
      fn[t < 4 ? t : (t == 4 ? 3 : 4)]();
      unsigned m = lostmask(z);
      if (t == 5 && ret == 0) syscall(SYS_exit_group, (int)m); /* the child reports its mask as its exit code */
      for (int c = 0; c < NC; c++) if (m >> c & 1) lost[c]++;
      if (t == 5) {
        int st = 0; waitpid((pid_t)ret, &st, 0);
        unsigned cm = WIFEXITED(st) ? (unsigned)WEXITSTATUS(st) : 0xff;
        for (int c = 0; c < NC; c++) if (cm >> c & 1) lostc[c]++;
      }
    }
    if (t == 4) { struct itimerval it = {{0, 0}, {0, 0}}; setitimer(ITIMER_REAL, &it, 0); }
    if (nth) { stop = 1; for (int i = 0; i < nth; i++) pthread_join(th[i], 0); }
    report(isa, names[t], z, lost, iters[t]);
    if (t == 5) report(isa, names[6], z, lostc, iters[t]);
  }
}
int main(void) {
  for (int i = 0; i < 2048 + 16; i++) { pat[i] = (uint8_t)(i * 13 + 7); clob[i] = (uint8_t)~pat[i]; }
  pid = getpid(); tid = gettid();
  unsigned a, b, c, d; unsigned long long xcr0 = 0;
  __get_cpuid(1, &a, &b, &c, &d);
  int osxsave = c >> 27 & 1;
  if (osxsave) { unsigned lo, hi; __asm__ volatile("xgetbv" : "=a"(lo), "=d"(hi) : "c"(0)); xcr0 = (unsigned long long)hi << 32 | lo; }
  __builtin_cpu_init();
  int avx2 = __builtin_cpu_supports("avx2"), avx512 = __builtin_cpu_supports("avx512f");
  printf("CPUID avx2 %s\nCPUID avx512f %s\nCPUID osxsave %s\nXCR0 0x%llx\n", avx2 ? "yes" : "no", avx512 ? "yes" : "no", osxsave ? "yes" : "no", xcr0);
  if (avx2 && (xcr0 & 6) == 6) run(0); else puts("VECSTATE avx2 not-exercised");
  if (avx512 && (xcr0 & 0xe6) == 0xe6) run(1); else puts("VECSTATE avx512 not-exercised");
  return 0;
}
EOF
gcc -O2 -pthread -o /tmp/vs /tmp/vs.c || { echo "VECSTATE build-failed"; exit 2; }
timeout 300 /tmp/vs; echo "VECSTATE exit $?"
