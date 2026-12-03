import ctypes, errno
libc = ctypes.CDLL(None, use_errno=True)
def t(n, *a):
    ctypes.set_errno(0)
    r = libc.syscall(ctypes.c_long(n), *[ctypes.c_long(x) for x in a])
    return 'ok' if r >= 0 else errno.errorcode.get(ctypes.get_errno(), str(ctypes.get_errno()))
print('R keyctl', t(250, 0, 0), flush=True)
print('R add_key', t(248, 0, 0, 0, 0, 0), flush=True)
print('R unshare', t(272, 0x10000000), flush=True)
