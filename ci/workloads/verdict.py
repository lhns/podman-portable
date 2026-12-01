#!/usr/bin/env python3
"""Gate of one workload job: prints its WL lines as a table to $GITHUB_STEP_SUMMARY and fails on any FAIL or INFRA line,
when no check passed, or when the workload script did not finish (no "WL <workload> done").
Usage: verdict.py results.txt workload mode"""
import os, re, sys

path, workload, mode = sys.argv[1:4]
rows, done = [], False
if os.path.exists(path):
    for line in open(path, encoding='utf-8', errors='replace'):
        line = line.strip()
        if line == f'WL {workload} done':
            done = True
        m = re.match(r'WL (\S+) (\S+) (PASS|FAIL|INFRA|SKIP) ?(.*)$', line)
        if m:
            rows.append((m[2], m[3], m[4].replace('|', ' / ')[:300]))
table = f'### {workload} ({mode})\n\n| check | result | detail |\n|---|---|---|\n' + ''.join(f'| {c} | {r} | {d} |\n' for c, r, d in rows)
if not done:
    table += '\nThe workload script did not finish (timeout or crash).\n'
s = os.environ.get('GITHUB_STEP_SUMMARY')
open(s, 'a', encoding='utf-8').write(table + '\n') if s else sys.stdout.write(table)
bad = [c for c, r, _ in rows if r in ('FAIL', 'INFRA')]
if bad or not done or not any(r == 'PASS' for _, r, _ in rows):
    sys.exit(f'failed: {bad or "no result"}')
