#!/usr/bin/env python3
"""The gate of an acceptance run, for the Windows and the Linux jobs alike: renders the STEP lines of steps.txt as a Markdown
table (appended to $GITHUB_STEP_SUMMARY when set, else printed) and fails unless steps 1..N all passed.
Usage: steps-table.py steps.txt title N"""
import os, re, sys

steps, title, n = sys.argv[1], sys.argv[2], int(sys.argv[3])
rows = []
for line in open(steps, encoding='utf-8', errors='replace'):
    m = re.match(r'STEP (\d+) (PASS|FAIL) (\S+) (.*)$', line.strip())
    if m:
        rows.append((int(m[1]), m[2], m[3], m[4].replace('|', ' / ')[:200]))
table = f'### {title}\n\n| step | result | name | detail |\n|---|---|---|---|\n'
table += ''.join(f'| {s} | {r} | {name} | {d} |\n' for s, r, name, d in sorted(set(rows)))
summary = os.environ.get('GITHUB_STEP_SUMMARY')
if summary:
    with open(summary, 'a', encoding='utf-8') as f:
        f.write(table + '\n')
else:
    sys.stdout.write(table)
passed = {s for s, r, _, _ in rows if r == 'PASS'}
bad = [s for s in range(1, n + 1) if s not in passed]
if bad:
    sys.exit('required steps failed: ' + ' '.join(map(str, bad)))
