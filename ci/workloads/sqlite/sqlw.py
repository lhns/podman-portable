# SQLite stress: sqlw.py init|check <db> <journal_mode> | write <db> <journal_mode> <rows> <writer id> [immediate|auto] [hold ms]
# immediate: BEGIN IMMEDIATE per insert; auto: a plain autocommit INSERT (what most apps do). hold: sleep that long inside each
# transaction (immediate only), to give a fast store the commit time of a slow one (a duration-matched control).
# The WRITER line also gives the transaction time (BEGIN to COMMIT done, median/p99) and the longest wait for the lock.
import sqlite3, sys, time

cmd, db, mode = sys.argv[1], sys.argv[2], sys.argv[3]

def connect():
    c = sqlite3.connect(db, timeout=10, isolation_level=None)
    c.execute('PRAGMA busy_timeout=10000')
    return c

if cmd == 'init':
    c = connect()
    print('journal_mode', c.execute(f'PRAGMA journal_mode={mode}').fetchone()[0])
    c.execute('CREATE TABLE IF NOT EXISTS t(id INTEGER PRIMARY KEY, w TEXT, n INTEGER, pad TEXT)')
elif cmd == 'write':
    n, w = int(sys.argv[4]), sys.argv[5]
    txn = sys.argv[6] if len(sys.argv) > 6 else 'immediate'
    hold = float(sys.argv[7]) / 1000 if len(sys.argv) > 7 else 0
    c = connect()
    c.execute(f'PRAGMA journal_mode={mode}')
    errs, first, t0 = 0, '', time.time()
    txms, waitmax = [], 0.0
    for i in range(n):
        try:
            a = time.perf_counter()
            if txn == 'immediate':
                c.execute('BEGIN IMMEDIATE')
                b = time.perf_counter()
                waitmax = max(waitmax, b - a)
                a = b
            c.execute('INSERT INTO t(w, n, pad) VALUES (?, ?, ?)', (w, i, 'x' * 100))
            if txn == 'immediate':
                if hold: time.sleep(hold)
                c.execute('COMMIT')
            txms.append((time.perf_counter() - a) * 1000)
        except sqlite3.Error as e:
            errs += 1
            first = first or repr(e)
            try: c.execute('ROLLBACK')
            except sqlite3.Error: pass
    txms.sort()
    q = lambda f: txms[min(len(txms) - 1, int(f * len(txms)))] if txms else 0
    print(f'WRITER {w} rows {n} errors {errs} secs {time.time() - t0:.1f} txn_ms {q(0.5):.1f}/{q(0.99):.1f} lock_wait_max_s {waitmax:.1f} first_error {first or "-"}')
    sys.exit(1 if errs else 0)
elif cmd == 'check':
    c = connect()
    print('COUNT', c.execute('SELECT count(*) FROM t').fetchone()[0])
    print('INTEGRITY', c.execute('PRAGMA integrity_check').fetchone()[0])
    print('MODE', c.execute('PRAGMA journal_mode').fetchone()[0])
