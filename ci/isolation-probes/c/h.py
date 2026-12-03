import os, errno, ctypes
libc = ctypes.CDLL(None, use_errno=True)
st = dict(l.split(':', 1) for l in open('/proc/self/status') if ':' in l)
for k in 'Seccomp', 'Seccomp_filters', 'NoNewPrivs', 'CapEff', 'CapBnd':
    print('R', k, st.get(k, '?').strip())
def e(f):
    try:
        f()
        return 'ok'
    except OSError as x:
        return errno.errorcode.get(x.errno, str(x.errno))
print('R uid', os.geteuid())
print('R etc', e(lambda: open('/etc/passwd', 'a').close()))
print('R wroot', e(lambda: open('/x', 'w').close()))
print('R wtmp', e(lambda: open('/tmp/x', 'w').close()))
def ch():
    open('/tmp/f', 'w').close()
    os.chown('/tmp/f', 1, 1)
print('R chown', e(ch))
r = libc.mount(b'none', b'/mnt', b'tmpfs', 0, None)
print('R mount', 'ok' if r == 0 else errno.errorcode.get(ctypes.get_errno(), str(ctypes.get_errno())))
