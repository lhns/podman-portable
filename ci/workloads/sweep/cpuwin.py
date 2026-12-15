# N busy processes for 14 s; prints "CPUWIN <cores>": the cgroup's usage_usec (cpu.stat) from 5 to 11 s over that wall time.
# On Linux the kernel's exact CPU time; on the engines the Sentry's tick-sampled count (node engine-linux-cpu-cap-undershoot).
import os, sys, time

def usage():
    for line in open('/sys/fs/cgroup/cpu.stat'):
        k, v = line.split()
        if k == 'usage_usec':
            return int(v)

n = int(sys.argv[1])
t0 = time.monotonic()
for _ in range(n):
    if os.fork() == 0:
        end = t0 + 14
        while time.monotonic() < end:
            for _ in range(1000):
                pass
        os._exit(0)
time.sleep(max(0, t0 + 5 - time.monotonic()))
a, ta = usage(), time.monotonic()
time.sleep(6)
b, tb = usage(), time.monotonic()
for _ in range(n):
    os.wait()
print('CPUWIN %.3f' % ((b - a) / 1e6 / (tb - ta)), flush=True)
