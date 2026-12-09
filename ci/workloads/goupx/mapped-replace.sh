# dpkg's replacement of a library a live process has mapped (round 2's apt upgrade of liblzma5), without apt: python3 maps
# liblzma from the image's lower layer (import lzma loads it, mmap maps it again), then does what dpkg does to the file:
# a backup hard link (the copy-up of a mapped file), the new version written beside it, a rename over the old name, and the
# unlink of the backup. Between the steps the mapping is read again (page faults after the copy-up and the replace).
# One line per step: STEP <name> rc=<errno>, MAP <when> same=<bool>; REPLACE-DONE at the end.
python3 - <<'PY'
import hashlib, lzma, mmap, os
f = os.path.realpath('/usr/lib/x86_64-linux-gnu/liblzma.so.5')
print('FILE', f, flush=True)
def step(name, fn):
    try:
        fn()
        print('STEP %s rc=0' % name, flush=True)
    except OSError as e:
        print('STEP %s rc=%d %s' % (name, e.errno, e.strerror), flush=True)
fd = os.open(f, os.O_RDONLY)
m = mmap.mmap(fd, 0, mmap.MAP_PRIVATE, mmap.PROT_READ)
os.close(fd)
m[:16]  # one page faulted in; the others fault only after the copy-up
with open(f, 'rb') as r:
    data = r.read()
want = hashlib.sha256(data).hexdigest()
def check(when):
    same = hashlib.sha256(m[:]).hexdigest() == want
    ok = lzma.decompress(lzma.compress(b'x' * 100000)) == b'x' * 100000
    print('MAP %s same=%s lzma=%s' % (when, same, ok), flush=True)
step('link-backup', lambda: os.link(f, f + '.dpkg-tmp'))
check('after-link')
def new():
    with open(f + '.dpkg-new', 'wb') as w:
        w.write(data)
        w.flush()
        os.fsync(w.fileno())
step('write-new', new)
step('rename-over', lambda: os.rename(f + '.dpkg-new', f))
check('after-rename')
step('unlink-backup', lambda: os.unlink(f + '.dpkg-tmp'))
check('after-unlink')
m.close()
print('REPLACE-DONE', flush=True)
PY
