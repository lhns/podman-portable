# Counts system calls in fixed wall time: argv[1] seconds of os.getppid() in a loop; prints "CALLS <n>". The Sentry's own
# work for these calls runs outside the stub processes, so a CPU job over the stubs does not cap it.
import os, sys, time

end, n = time.monotonic() + float(sys.argv[1]), 0
while time.monotonic() < end:
    for _ in range(1000):
        os.getppid()
    n += 1000
print("CALLS", n, flush=True)
