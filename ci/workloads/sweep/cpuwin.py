# N busy processes for 26 s; prints "CPUWIN <cores> user <cores> system <cores> errors <n>": the cgroup's usage_usec (cpu.stat)
# from 5 to 23 s over that wall time (18 s: over 6 s Windows' job cap read 0.559 for 0.5 with 4 processes, its known
# overshoot of 1 to 9 % per 3 s, sweep 49779287791), its user_usec and system_usec parts, and charge_clock_errors (engines only; - if absent).
# On Linux the kernel's exact CPU time; on the engines the charged host CPU time (gvisor-windows ADR 0065).
import os, sys, time

def stat():
    s = {}
    for line in open('/sys/fs/cgroup/cpu.stat'):
        f = line.split()
        if len(f) == 2 and f[1].isdigit():
            s[f[0]] = int(f[1])
    return s

n = int(sys.argv[1])
t0 = time.monotonic()
for _ in range(n):
    if os.fork() == 0:
        end = t0 + 26
        while time.monotonic() < end:
            for _ in range(1000):
                pass
        os._exit(0)
time.sleep(max(0, t0 + 5 - time.monotonic()))
a, ta = stat(), time.monotonic()
time.sleep(18)
b, tb = stat(), time.monotonic()
for _ in range(n):
    os.wait()
rate = lambda k: (b[k] - a[k]) / 1e6 / (tb - ta)
print('CPUWIN %.3f user %.3f system %.3f errors %s' % (rate('usage_usec'), rate('user_usec'), rate('system_usec'), b.get('charge_clock_errors', '-')), flush=True)
