#!/usr/bin/env python3
"""The workload x mode table of one run: reads <dir>/wl-<workload>-<mode>/results.txt and prints Markdown, one cell per job:
pass, or fail/infra with the failed checks, or "no result" when the job wrote nothing. wl-parked-<workload>-<mode> is a run with
--share-handles parked; it gets a row of its own.
Usage: table.py <dir with the downloaded wl-* artifacts>"""
import os, re, sys

root = sys.argv[1]
modes = ['native', 'rewrite', 'rewrite-fxsave']
cells = {}
for d in sorted(os.listdir(root)):
    m = re.match(r'wl-(parked-)?(.+)-(native|rewrite|rewrite-fxsave)$', d)
    if not m:
        continue
    w, mode = m[2], m[3]
    row = w + (' (parked handles)' if m[1] else '')
    p = os.path.join(root, d, 'results.txt')
    lines = open(p, encoding='utf-8', errors='replace').read().splitlines() if os.path.exists(p) else []
    fails = [l.split(' ', 4) for l in lines if re.match(rf'WL {re.escape(w)} \S+ (FAIL|INFRA) ', l + ' ')]
    done = f'WL {w} done' in lines
    if not lines:
        c = 'no result'
    elif fails:
        c = 'fail: ' + '; '.join(f'{f[2]} ({f[3].lower()})' for f in fails)
    elif not done:
        c = 'fail: did not finish'
    else:
        c = 'pass'
    cells[(row, mode)] = c
ws = sorted({w for w, _ in cells})
print('| workload | ' + ' | '.join(modes) + ' |')
print('|---|' + '---|' * len(modes))
for w in ws:
    print(f'| {w} | ' + ' | '.join(cells.get((w, m), '-') for m in modes) + ' |')
