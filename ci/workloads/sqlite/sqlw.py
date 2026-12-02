# SQLite stress: sqlw.py init|check <db> <journal_mode> | write <db> <journal_mode> <rows> <writer id> [immediate|auto]
# immediate: BEGIN IMMEDIATE per insert; auto: a plain autocommit INSERT (what most apps do).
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
    c = connect()
    c.execute(f'PRAGMA journal_mode={mode}')
    errs, first, t0 = 0, '', time.time()
    for i in range(n):
        try:
            if txn == 'immediate': c.execute('BEGIN IMMEDIATE')
            c.execute('INSERT INTO t(w, n, pad) VALUES (?, ?, ?)', (w, i, 'x' * 100))
            if txn == 'immediate': c.execute('COMMIT')
        except sqlite3.Error as e:
            errs += 1
            first = first or repr(e)
            try: c.execute('ROLLBACK')
            except sqlite3.Error: pass
    print(f'WRITER {w} rows {n} errors {errs} secs {time.time() - t0:.1f} first_error {first or "-"}')
    sys.exit(1 if errs else 0)
elif cmd == 'check':
    c = connect()
    print('COUNT', c.execute('SELECT count(*) FROM t').fetchone()[0])
    print('INTEGRITY', c.execute('PRAGMA integrity_check').fetchone()[0])
    print('MODE', c.execute('PRAGMA journal_mode').fetchone()[0])
