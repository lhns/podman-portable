#!/usr/bin/env python3
"""The gate of the proxy jobs (windows and linux): renders the PROXY lines of proxy.txt as a Markdown table (appended to
$GITHUB_STEP_SUMMARY when set, else printed) and fails unless every expected row is there and passes. INFO rows only report.
Usage: proxy-table.py proxy.txt title"""
import os, re, sys

EXPECTED = ['ctl-proxy-from-host', 'ctl-registry-tls', 'seed', 'ctl-direct-blocked', 'pull-dockerio', 'registry-push-pull', 'mirror',
            'container-proxy-env', 'container-fetch', 'build-run-proxy', 'restart', 'publish-with-proxy', 'client-with-proxy-env', 'info-docker-run-env']
path, title = sys.argv[1], sys.argv[2]
rows = {}
if os.path.exists(path):
    for line in open(path, encoding='utf-8', errors='replace'):
        m = re.match(r'PROXY (\S+) (PASS|FAIL|INFO)\s*(.*)$', line.strip())
        if m:
            rows[m[1]] = (m[2], m[3].replace('|', ' / ')[:200])
table = f'### {title}\n\n| row | result | detail |\n|---|---|---|\n'
table += ''.join(f'| {n} | {rows.get(n, ("MISSING", ""))[0]} | {rows.get(n, ("", ""))[1]} |\n' for n in EXPECTED)
summary = os.environ.get('GITHUB_STEP_SUMMARY')
if summary:
    with open(summary, 'a', encoding='utf-8') as f:
        f.write(table + '\n')
else:
    sys.stdout.write(table)
bad = [n for n in EXPECTED if not n.startswith('info-') and rows.get(n, ('MISSING',))[0] != 'PASS']
if bad:
    print('proxy rows that did not pass:', ', '.join(bad))
    sys.exit(1)
