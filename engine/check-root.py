#!/usr/bin/env python3
"""Build guard of the minimal engine root: every dynamically linked ELF file must find all its libraries inside the root.

Usage (as root): check-root.py <root>
Runs the root's own dynamic loader (`ld.so --list`) through chroot, so the host's libraries cannot hide a gap. Fails on any
"not found". Static files (the qemu emulators) have nothing to resolve.
"""
import os
import subprocess
import sys

root = sys.argv[1]
loader = next((l for l in ("/lib64/ld-linux-x86-64.so.2", "/usr/lib64/ld-linux-x86-64.so.2") if os.path.exists(root + l)), None)
if loader is None:
    sys.exit("check-root: no dynamic loader in the root")
checked, bad = 0, []
for base, dirs, names in os.walk(root):
    for n in names:
        p = os.path.join(base, n)
        if os.path.islink(p) or not os.path.isfile(p):
            continue
        try:
            with open(p, "rb") as f:
                if f.read(4) != b"\x7fELF":
                    continue
        except OSError:
            continue
        rel = "/" + os.path.relpath(p, root)
        r = subprocess.run(["chroot", root, loader, "--list", rel], capture_output=True, text=True)
        out = r.stdout + r.stderr
        checked += 1
        if "not found" in out:
            bad.append((rel, [l.strip() for l in out.splitlines() if "not found" in l]))
print("check-root: %d ELF files checked" % checked)
for rel, missing in bad:
    print("check-root: FAIL %s: %s" % (rel, "; ".join(missing)))
sys.exit(1 if bad else 0)
