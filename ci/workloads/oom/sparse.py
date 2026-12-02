# A 4 GB anonymous mapping with one byte touched every 64 MB: under --memory 256m it must not be killed.
import mmap

size = 4 << 30
m = mmap.mmap(-1, size)
for off in range(0, size, 64 << 20):
    m[off] = 1
print("SPARSE ok memory.current", open("/sys/fs/cgroup/memory.current").read().strip(), flush=True)
