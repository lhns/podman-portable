# Work done in fixed wall time with few system calls: forks argv[1] processes; each counts loop rounds and reads the clock
# only every 2000 rounds (about every 0.1 s), for argv[2] seconds; prints "WORK <total rounds>".
import os, sys, time

n, secs = int(sys.argv[1]), float(sys.argv[2])
r, w = os.pipe()
for _ in range(n):
    if os.fork() == 0:
        os.close(r)
        end, c = time.monotonic() + secs, 0
        while True:
            for _ in range(2000):
                for _ in range(1000):
                    pass
                c += 1
            if time.monotonic() >= end:
                break
        os.write(w, (str(c) + "\n").encode())
        os._exit(0)
os.close(w)
total = sum(int(x) for x in os.fdopen(r).read().split())
for _ in range(n):
    os.wait()
print("WORK", total, flush=True)
