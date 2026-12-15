# Joins a new session keyring in each of N short-lived processes, as crun does at every container create and exec, and counts the
# joins that fail. A keyring no process holds any more is freed on Linux; the Sentry kept all of them, so the 201st join failed
# with EDQUOT (node sentry-keyring-release). Prints "KEYJOIN <n> <failed> <first failure>".
import ctypes, os, sys

libc = ctypes.CDLL(None, use_errno=True)
SYS_KEYCTL, KEYCTL_JOIN_SESSION_KEYRING = 250, 1  # x86_64

n = int(sys.argv[1])
bad, first = 0, ''
for i in range(n):
    pid = os.fork()
    if pid == 0:
        r = libc.syscall(SYS_KEYCTL, KEYCTL_JOIN_SESSION_KEYRING, None)
        os._exit(0 if r > 0 else (ctypes.get_errno() or 255))
    _, st = os.waitpid(pid, 0)
    if st:
        bad += 1
        first = first or 'join %d: errno %d' % (i + 1, os.waitstatus_to_exitcode(st))
print('KEYJOIN', n, bad, first, flush=True)
