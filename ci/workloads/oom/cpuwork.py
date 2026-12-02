# Work done in fixed wall time: forks argv[1] processes that each count loop rounds for argv[2] seconds of wall clock;
# prints "WORK <total rounds>". A CPU cap shows as fewer rounds (a throttled process does not run).
import os, sys, time

n, secs = int(sys.argv[1]), float(sys.argv[2])
r, w = os.pipe()
for _ in range(n):
    if os.fork() == 0:
        os.close(r)
        end, c = time.monotonic() + secs, 0
        while time.monotonic() < end:
            for _ in range(1000):
                pass
            c += 1
        os.write(w, (str(c) + "\n").encode())
        os._exit(0)
os.close(w)
total = sum(int(x) for x in os.fdopen(r).read().split())
for _ in range(n):
    os.wait()
print("WORK", total, flush=True)
