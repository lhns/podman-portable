#!/usr/bin/env python3
"""Isolation table: python3 table.py <dir with results.txt files below it>.
Rows are probe ids, columns the targets; a gated row (not info.*) whose value differs from linux-podman is a gap.
linux-podman is rootful Podman of the engine's version on real Linux; linux-podman-5.7 (the runner's) is for reference only.
Prints markdown; exits 1 on a gap, a harness-error or a missing value."""
import os, sys
COLS = ['linux-podman', 'linux-engine', 'windows-native', 'windows-rewrite', 'windows-rewrite-fxsave', 'linux-podman-5.7']
REF_COLS = {'linux-podman-5.7'}  # shown, never compared
FILL_COLS = ['linux-podman', 'linux-engine', 'windows-native']  # the disk-fill jobs run these only
FILL_GROUPS = ('fill', 'reserve')  # fill.* (reserve off) and reserve.* (the default reserve; no accepted or known differences)

# Rows where ours differs from linux-podman by design: shown as accepted, not a gap.
ACCEPTED = {}
# A symlink cannot carry the user xattr the engine keeps owners in, so a non-root creator's symlink keeps the default owner.
for _pl in ('vol', 'share'):
    ACCEPTED[f'owner.{_pl}.create-symlink'] = 'a host symlink cannot hold the owner xattr (it keeps the default owner)'
    for _k in ('abs', 'reldang', 'relfile', 'reldir'):
        ACCEPTED[f'chown.{_pl}.{_k}'] = 'lchown of a symlink is not kept (a host symlink cannot hold the owner xattr)'
# On a full volume Podman's info fails on Linux too (it records a container's exit code first); our client is the remote one,
# whose version asks the server's info, while the baseline's local client answers version by itself.
ACCEPTED['fill.share.api.version'] = 'the remote client asks the server for info, which fails on a full volume as podman info does on Linux'
# At the reserve the baseline's run fails inside crun (open //run/.containerenv: No such file or directory, run 47166387940) while
# its create works; ours runs, which is what the reserve is for (gvisor-windows ADR 0044, results 3t).
ACCEPTED['reserve.share.api.run'] = 'the reserve keeps run working; the ext4-reserve baseline fails it inside crun (results 3t)'

# Known defects, not by design: a difference in the listed columns only is shown as known, not a gap, until the node is done.
KNOWN = {}
# With --disk-reserve 0, a store filled to exactly 0 free leaves the filling container unremovable on the Linux engine (c/storage's
# temp dir and sqlite need a block); whether a run hits 0 depends on the starting free space to the block (pad control 49314356835).
KNOWN['fill.store.recover'] = ({'linux-engine'}, 'reserve off: a store filled to exactly 0 free blocks the container removal (pp:engine-linux-full-store-zero-free)')

data, details = {}, {}
for root, _, files in os.walk(sys.argv[1]):
    if 'results.txt' not in files:
        continue
    target = None
    for line in open(os.path.join(root, 'results.txt'), encoding='utf-8', errors='replace'):
        p = line.rstrip('\n').split(' ', 2)
        if p[0] == 'TARGET':
            target = p[1]
        elif p[0] == 'PROBE' and target and len(p) == 3:
            data.setdefault(p[1], {})[target] = p[2]
        elif p[0] == 'DETAIL' and target and len(p) == 3:
            details.setdefault(p[1], {}).setdefault(target, []).append(p[2])

# MODES (the dispatch's Windows modes, comma list) narrows the Windows columns; every other column is always expected, so a
# target that reported nothing (e.g. its build failed) shows as missing values, never as a clean table.
modes = [m.strip() for m in os.environ.get('MODES', '').split(',') if m.strip()]
if modes:
    COLS = [c for c in COLS if not c.startswith('windows-') or c[len('windows-'):] in modes]

def group(i):
    s = i.split('.')
    return s[1] if s[0] == 'info' and len(s) > 1 else s[0]

ids = sorted(data, key=lambda i: (group(i), i.startswith('info.'), i))
gaps, problems, used, known = [], [], [], []
lines = ['| probe | ' + ' | '.join(COLS) + ' | gap |', '|' + '---|' * (len(COLS) + 2)]
last = None
for i in ids:
    if group(i) != last:
        last = group(i)
        lines.append(f'| **{last}** |' + ' |' * (len(COLS) + 1))
    gated = not i.startswith('info.')
    exp = FILL_COLS if group(i) in FILL_GROUPS else COLS
    row, base, diff = data[i], data[i].get('linux-podman'), []
    cells = []
    for c in COLS:
        v = row.get(c)
        if v is None:
            if c in exp and c not in REF_COLS:
                problems.append(f'{i}: no value for {c}')
                v = 'MISSING'
            else:
                v = ''
        elif v == 'harness-error' and c not in REF_COLS:
            problems.append(f'{i}: harness-error on {c}')
        elif gated and c != 'linux-podman' and c not in REF_COLS and v != 'n/a' and base not in (None, 'n/a') and v != base:
            diff.append(c)
            v = f'**{v}**'
        cells.append(v.replace('|', '\|'))
    acc = bool(diff) and i in ACCEPTED
    kn = bool(diff) and not acc and i in KNOWN and set(diff) <= KNOWN[i][0]
    if acc:
        used.append(i)
    elif kn:
        known.append(f'{i}: linux-podman={base} vs ' + ', '.join(f'{c}={row[c]}' for c in diff) + f': {KNOWN[i][1]}')
    elif diff:
        gaps.append(f'{i}: linux-podman={base} vs ' + ', '.join(f'{c}={row[c]}' for c in diff))
    lines.append(f'| {i} | ' + ' | '.join(cells) + f' | {"accepted" if acc else "known" if kn else "GAP" if diff else ""} |')
print('\n'.join(lines))
print('\n### Gaps (ours differs from linux-podman)\n')
print('\n'.join(f'- {g}' for g in gaps) or 'none')
print('\n### Accepted differences (by design)\n')
print('\n'.join(f'- {k}{" (differs in this run)" if k in used else ""}: {v}' for k, v in ACCEPTED.items()))
print('\n### Known defects (not gated until fixed)\n')
print('\n'.join(f'- {k}' for k in known) or 'none')
print('\n### Problems (harness errors, missing values)\n')
print('\n'.join(f'- {p}' for p in problems) or 'none')
sys.exit(1 if gaps or problems else 0)
