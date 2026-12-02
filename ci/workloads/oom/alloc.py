# Allocates 64 MB chunks up to the cap (MB, argv[1]), touching every page; prints "ALLOC <total MB>" after each, flushed.
import sys

cap = int(sys.argv[1])
chunks, mb = [], 0
try:
    while mb < cap:
        chunks.append(bytearray(b"\xa5") * (64 * 1024 * 1024))  # filled, so every page is really used
        mb += 64
        print("ALLOC", mb, flush=True)
except MemoryError:
    print("MEMORYERROR at", mb, flush=True)
    sys.exit(3)
print("CAPREACHED", mb, flush=True)
