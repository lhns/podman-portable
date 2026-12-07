#!/usr/bin/env python3
"""The workload x mode table of one run: reads <dir>/wl-<workload>-<mode>/results.txt and prints Markdown, one cell per job:
pass, or fail/infra with the failed checks, or "no result" when the job wrote nothing. Info checks (run.ps1's Result, not
gated) that would fail are listed as "info fail" (in place of pass). wl-parked-<workload>-<mode> is a run with --share-handles
parked; it gets a row of its own. Modes linux and stock are the Linux jobs (the Linux engine, the runner's own Docker).
Usage: table.py <dir with the downloaded wl-* artifacts>"""
import os, re, sys

root = sys.argv[1]
modes = ['native', 'rewrite', 'rewrite-fxsave', 'linux', 'stock']
cells = {}
for d in sorted(os.listdir(root)):
    m = re.match(r'wl-(parked-)?(.+)-(native|rewrite-fxsave|rewrite|linux|stock)$', d)
    if not m:
        continue
    w, mode = m[2], m[3]
    row = w + (' (parked handles)' if m[1] else '')
    p = os.path.join(root, d, 'results.txt')
    lines = open(p, encoding='utf-8', errors='replace').read().splitlines() if os.path.exists(p) else []
    fails = [l.split(' ', 4) for l in lines if re.match(rf'WL {re.escape(w)} \S+ (FAIL|INFRA) ', l + ' ')]
    done = f'WL {w} done' in lines
    info = [l.split(' ', 3)[2] for l in lines if re.match(rf'WL {re.escape(w)} \S+ SKIP not gated, would be FAIL', l)]
    if not lines:
        c = 'no result'
    elif fails:
        c = 'fail: ' + '; '.join(f'{f[2]} ({f[3].lower()})' for f in fails)
    elif not done:
        c = 'fail: did not finish'
    else:
        c = 'pass'
    if info:
        c = ('' if c == 'pass' else c + '; ') + 'info fail: ' + ', '.join(info)
    cells[(row, mode)] = c
ws = sorted({w for w, _ in cells})
modes = [m for m in modes if any(k[1] == m for k in cells)]
print('| workload | ' + ' | '.join(modes) + ' |')
print('|---|' + '---|' * len(modes))
for w in ws:
    print(f'| {w} | ' + ' | '.join(cells.get((w, m), '-') for m in modes) + ' |')
