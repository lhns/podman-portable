#!/usr/bin/env python3
"""Builds ./cmd/podman in the current folder with the build settings Go embedded in a packaged podman, then compares.
Usage: podman-buildinfo.py <packaged podman> <out binary> <tag commit>
The tags, ldflags, buildmode and CGO settings come from `go version -m <packaged podman>`, not from a list kept here, so the
patched binary is built like the package it replaces. Exit 1 when the new binary's build tags, libraries or version differ."""
import ast
import os
import re
import subprocess
import sys

pkg, out, commit = sys.argv[1:4]


def info(path):
    """(go version, {setting: value}, [deps]) of a Go binary."""
    o = subprocess.run(['go', 'version', '-m', path], check=True, capture_output=True, text=True).stdout.splitlines()
    # (Fedora's toolchain writes go1.27.3-X:nodwarf5 where go.dev's with GOEXPERIMENT=nodwarf5 writes go1.27.3 X:nodwarf5)
    ver, build, deps = re.sub(r'[- ]X:', ' X:', o[0].split(': ', 1)[1].strip()), {}, []
    for l in o[1:]:
        f = l.lstrip('\t').split('\t')
        if f[0] == 'build':
            k, _, v = f[1].partition('=')
            build[k] = ast.literal_eval(v) if v.startswith('"') else v
        elif f[0] == 'dep':
            deps.append(' '.join(f[1:3]))
    return ver, build, deps


ver, want, deps = info(pkg)
for k in ('-tags', '-ldflags'):
    if not want.get(k):
        sys.exit(f'podman-buildinfo: FAIL: the packaged binary records no {k}')
print(f'packaged: {ver}, tags {want["-tags"]}')
print(f'packaged ldflags: {want["-ldflags"]}')
for k, v in sorted(want.items()):
    if k.startswith('CGO_') or k in ('GOARCH', 'GOOS', 'GOAMD64', 'GOEXPERIMENT', '-buildmode', '-trimpath', '-gcflags', '-asmflags'):
        print(f'packaged {k}={v}')


def prune(v, what):
    """Drops flags that name a file this container lacks (rpm macros point at /builddir and rpm-only specs)."""
    out = []
    for t in v.split(' '):
        m = re.search(r'[=,](/[^\s,\'"]+)', t)
        if m and not os.path.exists(m.group(1)):
            print(f'dropped from {what}: {t} (no {m.group(1)})')
            t = (t[:1] if t[:1] in '\'"' else '') + (t[-1:] if len(t) > 1 and t[-1:] in '\'"' else '')
            if not t:
                continue
        out.append(t)
    return ' '.join(out)


for k in list(want):
    if k.startswith('CGO_') or k == '-ldflags':
        want[k] = prune(want[k], k)
m = re.search(r'-X\s+\S*define\.gitCommit=(\S*)', want.get('-ldflags', ''))
if m and m.group(1) != commit:
    print(f'gitCommit {m.group(1)!r} -> tag commit {commit}')
    want['-ldflags'] = want['-ldflags'].replace(m.group(0), m.group(0).replace(m.group(1), commit))
args = ['go', 'build', '-o', out]
for k in ('-buildmode', '-tags', '-ldflags', '-gcflags', '-asmflags'):
    if k in want:
        args.append(f'{k}={want[k]}')
if want.get('-trimpath') == 'true':
    args.append('-trimpath')
env = dict(os.environ)
for k, v in want.items():
    if re.fullmatch(r'CGO_\w+|GOARCH|GOOS|GOAMD64|GOEXPERIMENT|GOFIPS140', k):
        env[k] = v
args.append('./cmd/podman')
print('build:', args)
subprocess.run(args, check=True, env=env)
subprocess.run(['strip', '--strip-all', out], check=True)  # the package strips too; buildinfo stays

nver, got, ndeps = info(out)
bad = []


def same(what, a, b, fatal=True):
    ok = a == b
    print(f'{"same" if ok else "DIFFERENT"}: {what}')
    if not ok:
        print(f'  packaged: {a}\n  patched:  {b}')
        if fatal:
            bad.append(what)


same('go version', ver, nver)
same('build tags', want.get('-tags'), got.get('-tags'))
same('buildmode', want.get('-buildmode'), got.get('-buildmode'))
same('cgo/target settings', {k: v for k, v in want.items() if k.startswith('CGO_') or k in ('GOARCH', 'GOOS', 'GOAMD64')},
     {k: v for k, v in got.items() if k.startswith('CGO_') or k in ('GOARCH', 'GOOS', 'GOAMD64')})
same('ldflags', want.get('-ldflags'), got.get('-ldflags'), fatal=False)
same('modules', deps, ndeps, fatal=False)


def libs(p):
    return sorted(l.split()[0] for l in subprocess.run(['ldd', p], capture_output=True, text=True).stdout.splitlines() if l.strip())


same('ldd libraries', libs(pkg), libs(out))
v = lambda p: subprocess.run([p, '--version'], capture_output=True, text=True).stdout.strip()
same('podman --version', v(pkg), v(out))
data = open(out, 'rb').read()
# libpod's options are one constant string. containers/image's blob-info cache has its own
# "?_loc=auto&_sync=FULL&_foreign_keys=1&_txlock=exclusive", so the unpatched libpod string is told by its &_cslike=TRUE.
new = b'?_loc=auto&_sync=NORMAL&_foreign_keys=1&_txlock=exclusive&_cslike=TRUE'
wal = b'podman-portable: setting the WAL journal mode of the database'  # (sqliteUseWAL's error text)
old = b'?_loc=auto&_sync=FULL&_foreign_keys=1&_txlock=exclusive&_cslike=TRUE'
print(f'patched libpod options in the binary: {new in data}; unpatched: {old in data}')
if new not in data or wal not in data or old in data:
    bad.append('patch not in the binary')
print(f'sizes: packaged {os.path.getsize(pkg)}, patched {os.path.getsize(out)}')
if bad:
    sys.exit('podman-buildinfo: FAIL: ' + ', '.join(bad))
print('podman-buildinfo: patched podman matches the packaged build')
