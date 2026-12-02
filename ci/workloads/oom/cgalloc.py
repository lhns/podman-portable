# Probe for the memory-limit ADR: allocates 64 MB chunks (every page touched) up to argv[1] MB and after each prints
# "CG <alloc MB> <memory.current bytes> <ms to read it>". Reads /sys/fs/cgroup/memory.current of the container's cgroup.
# Optional argv[2]: seconds to hold the memory after the cap (for podman stats).
import sys, time

cap = int(sys.argv[1])
hold = int(sys.argv[2]) if len(sys.argv) > 2 else 0


def current():
    t = time.perf_counter()
    try:
        with open("/sys/fs/cgroup/memory.current") as f:
            v = f.read().strip()
    except OSError as e:
        v = "ERR:" + e.__class__.__name__
    return v, (time.perf_counter() - t) * 1000


v, ms = current()
print("CG", 0, v, "%.2f" % ms, flush=True)
chunks, mb = [], 0
try:
    while mb < cap:
        chunks.append(bytearray(b"\xa5") * (64 * 1024 * 1024))
        mb += 64
        v, ms = current()
        print("CG", mb, v, "%.2f" % ms, flush=True)
except MemoryError:
    print("MEMORYERROR at", mb, flush=True)
    sys.exit(3)
for f in ("memory.max", "memory.events"):
    try:
        print("FILE", f, open("/sys/fs/cgroup/" + f).read().replace("\n", ","), flush=True)
    except OSError as e:
        print("FILE", f, "ERR", e, flush=True)
print("CAPREACHED", mb, flush=True)
time.sleep(hold)
