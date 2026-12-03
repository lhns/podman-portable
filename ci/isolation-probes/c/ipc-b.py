import ctypes, os
libc = ctypes.CDLL(None, use_errno=True)
r = libc.shmget(ctypes.c_int(0x1234), ctypes.c_size_t(0), ctypes.c_int(0))
print('R sysv', 'visible' if r >= 0 else 'hidden')
print('R devshm', 'visible' if os.path.exists('/dev/shm/iso-flag') else 'hidden')
