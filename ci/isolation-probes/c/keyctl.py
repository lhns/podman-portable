import ctypes, errno
libc = ctypes.CDLL(None, use_errno=True)
def t(*a):
    ctypes.set_errno(0)
    r = libc.syscall(ctypes.c_long(250), *[ctypes.c_long(x) for x in a], *[ctypes.c_long(0)] * (4 - len(a)))
    return 'ok' if r >= 0 else errno.errorcode.get(ctypes.get_errno(), str(ctypes.get_errno()))
ids = {'z': 0, 'm1': -1, 'm2': -2, 'm3': -3, 'm4': -4, 'm5': -5, 'm6': -6, 'm7': -7, 'm8': -8, 'm9': -9, 'n12345': 12345}
for op, name in ((0, 'get'), (6, 'describe'), (11, 'read'), (999, 'op999')):
    for n, i in ids.items():
        print('R', f'{name}.{n}', t(op, i), flush=True)
# JOIN_SESSION_KEYRING takes a name pointer, not an id: NULL only, and last because it changes the session keyring.
print('R join.z', t(1, 0), flush=True)
