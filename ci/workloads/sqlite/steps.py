# The file operations of one SQLite rollback-journal (DELETE, synchronous=FULL) commit on Unix, timed step by step:
# steps.py <dir> [commits]. Prints one STEPS line: median ms of each step and of the whole commit. On Windows the fcntl locks
# and the directory sync are skipped (SQLite's Windows VFS does neither).
import os, statistics, sys, time

d = sys.argv[1]
n = int(sys.argv[2]) if len(sys.argv) > 2 else 300
unix = os.name == 'posix'
if unix:
    import fcntl, struct
sync = getattr(os, 'fdatasync', os.fsync)
db, jn = os.path.join(d, 'steps.db'), os.path.join(d, 'steps.db-journal')
flags = os.O_RDWR | os.O_CREAT | getattr(os, 'O_BINARY', 0)
fd = os.open(db, flags, 0o644)
os.pwrite(fd, b'\0' * 65536, 0) if unix else (os.lseek(fd, 0, 0), os.write(fd, b'\0' * 65536))
page = b'p' * 4096


def pwrite(f, b, off):
    if unix:
        os.pwrite(f, b, off)
    else:
        os.lseek(f, off, 0)
        os.write(f, b)


def lock(typ, start, length):
    # SQLite's unix VFS: F_SETLK (never waits) on bytes at 1 GiB (pending, reserved, shared range).
    fcntl.fcntl(fd, fcntl.F_SETLK, struct.pack('hhqqi', typ, 0, start, length, 0))


PENDING = 0x40000000
t = {k: [] for k in ('lock', 'create', 'write_journal', 'sync_journal', 'sync_dir', 'sync_journal_2', 'write_db', 'sync_db', 'unlink', 'unlock', 'total')}
for i in range(n):
    c0 = time.perf_counter()

    def mark(k, a):
        b = time.perf_counter()
        t[k].append((b - a) * 1000)
        return b

    a = c0
    if unix:
        lock(fcntl.F_RDLCK, PENDING, 1); lock(fcntl.F_RDLCK, PENDING + 2, 510); lock(fcntl.F_UNLCK, PENDING, 1)
        lock(fcntl.F_WRLCK, PENDING + 1, 1)
    a = mark('lock', a)
    jfd = os.open(jn, flags, 0o644)
    a = mark('create', a)
    pwrite(jfd, b'h' * 512, 0); pwrite(jfd, page + b'cksm', 512)
    a = mark('write_journal', a)
    sync(jfd)
    a = mark('sync_journal', a)
    if unix:  # SQLite syncs the directory once after it created the journal, with fdatasync as its other syncs
        dfd = os.open(d, os.O_RDONLY)
        try:
            sync(dfd)
        except OSError:
            pass
        os.close(dfd)
    a = mark('sync_dir', a)
    pwrite(jfd, b'H' * 28, 0); sync(jfd)
    a = mark('sync_journal_2', a)
    if unix:
        lock(fcntl.F_WRLCK, PENDING, 1); lock(fcntl.F_WRLCK, PENDING + 2, 510)
    pwrite(fd, page, 4096 * (1 + i % 15))
    a = mark('write_db', a)
    sync(fd)
    a = mark('sync_db', a)
    os.close(jfd); os.unlink(jn)
    a = mark('unlink', a)
    if unix:
        lock(fcntl.F_UNLCK, PENDING, 512)
    a = mark('unlock', a)
    t['total'].append((a - c0) * 1000)
os.close(fd)
os.unlink(db)
print('STEPS ' + ' '.join(f'{k}={statistics.median(v):.2f}' for k, v in t.items() if v) + f' ms median of {n} commits')
