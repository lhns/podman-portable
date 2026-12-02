import os, errno
def e(f):
    try:
        return 'ok', f()
    except OSError as x:
        return errno.errorcode.get(x.errno, str(x.errno)), None
for n, p in [('root', '/'), ('tmp', '/tmp'), ('run', '/run'), ('varlib', '/var/lib'), ('vol', '/v')]:
    t, _ = e(lambda: os.getxattr(p, 'system.posix_acl_default'))
    l, v = e(lambda: os.listxattr(p))
    print('R', 'acl-' + n, t, 'listxattr=' + l, v)
