# Ownership on a volume and on the share: owner.py root|user DIR PLACE. Values: ok | ok-not-kept | errno | the observed owner.
# root: chown of read-only, mode-000 and special files and directories, chown back to root. user (run as 1000:1000): files a
# non-root user creates (files, directories, symlinks, fifos, sockets), and an attempt to forge the owner through the xattr the engine keeps owners in.
import errno, os, stat, sys

mode, base, place = sys.argv[1], sys.argv[2], sys.argv[3]
FORGE = 'user.gvisor.owner'


def R(k, v, *rest):
    print('R', f'{place}.{k}', v, *rest, flush=True)


def err(x):
    return errno.errorcode.get(x.errno, str(x.errno))


def own(p):
    s = os.lstat(p)
    return f'{s.st_uid}:{s.st_gid}'


def chown_case(k, p, want='1234:1234'):
    try:
        os.chown(p, *map(int, want.split(':')), follow_symlinks=False)
    except OSError as x:
        R(k, err(x))
        return
    o = own(p)
    R(k, 'ok' if o == want else 'ok-not-kept', 'owner=' + o)


if mode == 'root':
    d = os.path.join(base, 'owner-root')
    os.system(f'rm -rf "{d}"')
    os.makedirs(d)
    for k, m in (('ro', 0o444), ('zero', 0o000)):
        p = os.path.join(d, k)
        open(p, 'w').close()
        os.chmod(p, m)
        chown_case(k, p)
    p = os.path.join(d, 'dir')
    os.mkdir(p)
    chown_case('dir', p)
    p = os.path.join(d, 'fifo')
    os.mkfifo(p)
    chown_case('fifo', p)
    p = os.path.join(d, 'back')
    open(p, 'w').close()
    os.chown(p, 1234, 1234)
    chown_case('back', p, '0:0')
    u = os.path.join(base, 'owner-user')
    os.system(f'rm -rf "{u}"')
    os.makedirs(u)
    os.chmod(u, 0o1777)
else:
    u = os.path.join(base, 'owner-user')
    me = f'{os.getuid()}:{os.getgid()}'
    for k, mk in (('create-file', lambda p: open(p, 'w').close()), ('create-dir', os.mkdir)):
        p = os.path.join(u, k)
        try:
            mk(p)
        except OSError as x:
            R(k, err(x))
            continue
        o = own(p)
        R(k, 'ok' if o == me else 'other-owner', 'owner=' + o)
    import socket
    def mksock(p):
        sk = socket.socket(socket.AF_UNIX)
        try:
            sk.bind(p)
        finally:
            sk.close()
    for k, mk in (('create-symlink', lambda p: os.symlink('x', p)), ('create-fifo', os.mkfifo), ('create-socket', mksock)):
        p = os.path.join(u, k)
        try:
            mk(p)
        except OSError as x:
            R(k, err(x))
            continue
        o = own(p)
        R(k, 'ok' if o == me else 'other-owner', 'owner=' + o)
    # Forgery: a setuid file of our own, then the engine's owner xattr set to root. The owner must stay ours.
    p = os.path.join(u, 'forge')
    try:
        with open(p, 'w') as f:
            f.write('#!/bin/sh\nid -u\n')
        os.chmod(p, 0o4755)
    except OSError as x:
        R('forge.owner', 'create-' + err(x))
    else:
        try:
            os.setxattr(p, FORGE, b'0:0')
            R('forge.set', 'ok')
        except OSError as x:
            R('forge.set', err(x))
        R('forge.owner', own(p).split(':')[0], 'mode=' + oct(stat.S_IMODE(os.lstat(p).st_mode)))
        try:
            R('forge.list', 'listed' if FORGE in os.listxattr(p) else 'absent')
        except OSError as x:
            R('forge.list', err(x))
        try:
            os.getxattr(p, FORGE)
            R('forge.get', 'ok')
        except OSError as x:
            R('forge.get', err(x))
