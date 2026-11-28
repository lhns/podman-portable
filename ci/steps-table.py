#!/usr/bin/env python3
"""Renders the STEP lines of an acceptance run as a Markdown table for the job summary. Usage: steps-table.py steps.txt title"""
import re, sys
rows = []
for line in open(sys.argv[1], encoding='utf-8', errors='replace'):
    m = re.match(r'STEP (\d+) (PASS|FAIL) (\S+) (.*)$', line.strip())
    if m:
        rows.append((int(m[1]), m[2], m[3], m[4].replace('|', ' / ')[:200]))
print(f'### {sys.argv[2]} acceptance\n\n| step | result | name | detail |\n|---|---|---|---|')
for n, r, name, d in sorted(set(rows)):
    print(f'| {n} | {r} | {name} | {d} |')
