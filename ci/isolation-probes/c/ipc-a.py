import ctypes, time
libc = ctypes.CDLL(None, use_errno=True)
r = libc.shmget(ctypes.c_int(0x1234), ctypes.c_size_t(4096), ctypes.c_int(0o1666))
open('/dev/shm/iso-flag', 'w').write('x')
print('R ready', r, flush=True)
time.sleep(600)
