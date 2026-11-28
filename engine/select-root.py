#!/usr/bin/env python3
"""Selects the files of the minimal engine root (ADR 0008) from the stock image tree.

Usage: select-root.py <dump dir> <stock root> <out file list> [summary file]

The dump dir holds what `rpm` printed inside the pinned image (build-image.sh): requires.tsv, provides.tsv, files.tsv, sizes.tsv.
The root is: the hard-requires closure of `podman` (requirements that only a package scriptlet needs do not count), a few
packages and paths that are always kept (below), minus documentation, translations and similar. Podman's own files are
the stock image's files, byte for byte. Prints the size per package and the total; the first CI build is where to read them.
"""
import collections
import glob
import os
import sys

dump, stock, out = sys.argv[1:4]
summary = sys.argv[4] if len(sys.argv) > 4 else None

ROOT_PACKAGE = "podman"
# Packages kept besides the closure: the file system layout, what the launcher runs in the engine (sh, rm, mkdir, `podman system
# dial-stdio`), Podman's helpers (some are only recommended by podman; run --init needs catatonit), git (podman build from a git
# URL), the network and process tools Podman and netavark call, and the certificates and zone data.
ALWAYS_PACKAGES = [
    "filesystem", "setup", "basesystem", "glibc", "glibc-common", "bash", "coreutils", "coreutils-common", "findutils", "grep", "sed", "gawk",
    "tar", "gzip", "xz", "util-linux", "util-linux-core", "procps-ng", "shadow-utils", "iproute", "nftables", "iptables-nft", "iptables-libs",
    "ca-certificates", "tzdata", "containers-common", "containers-common-extra", "conmon", "crun", "netavark", "aardvark-dns", "passt",
    "catatonit", "git-core",
]
# Directories and files taken from the stock tree as they are (also what no package owns, such as the generated CA bundle).
ALWAYS_DIRS = ["/etc/pki", "/etc/ssl", "/usr/share/pki", "/usr/share/containers", "/etc/containers", "/usr/share/zoneinfo",
               "/usr/lib/locale/C.utf8", "/etc/alternatives"]
ALWAYS_GLOBS = ["/etc/passwd", "/etc/group", "/etc/hosts", "/etc/hostname", "/etc/resolv.conf", "/etc/nsswitch.conf", "/etc/shadow",
                "/etc/gshadow", "/etc/subuid", "/etc/subgid", "/etc/shells", "/etc/protocols", "/etc/services", "/etc/localtime",
                "/etc/os-release", "/etc/login.defs", "/etc/ld.so.*", "/etc/ld.so.conf.d/*", "/etc/profile", "/etc/bashrc",
                "/etc/mtab", "/etc/fstab",
                # The emulators of `--platform`: five architectures with their binfmt configuration; the other emulators are dropped.
                *["/usr/bin/qemu-%s-static" % a for a in ("aarch64", "arm", "riscv64", "ppc64le", "s390x")],
                *["/usr/lib/binfmt.d/qemu-%s-static.conf" % a for a in ("aarch64", "arm", "riscv64", "ppc64le", "s390x")]]
MUST_EXIST = ["/usr/bin/podman", "/usr/bin/bash", "/usr/bin/git", "/usr/bin/qemu-aarch64-static", "/usr/bin/qemu-s390x-static"]
# Never taken from a package: documentation, translations, completions, the rpm database and caches, build-id links.
PRUNE = ["/usr/share/doc", "/usr/share/man", "/usr/share/info", "/usr/share/locale", "/usr/lib/locale", "/usr/share/bash-completion",
         "/usr/share/zsh", "/usr/share/fish", "/usr/share/vim", "/usr/share/licenses", "/usr/lib/.build-id", "/var/cache", "/var/lib/rpm",
         "/usr/lib/sysimage/rpm", "/var/lib/dnf", "/usr/lib/udev/hwdb.bin", "/usr/lib/udev/hwdb.d", "/usr/share/gdb", "/usr/share/systemtap"]
# RPMSENSE flags of a requirement that only a scriptlet or the transaction needs (pre, post, preun, postun, pretrans, posttrans).
SCRIPT_FLAGS = 0x200 | 0x400 | 0x800 | 0x1000 | 0x80 | 0x20


def rows(name):
    with open(os.path.join(dump, name), encoding="utf-8", errors="replace") as f:
        for line in f:
            p = line.rstrip("\n").split("\t")
            if p and p[0]:
                yield p


sizes = {p[0]: int(p[1]) for p in rows("sizes.tsv")}
provides = collections.defaultdict(set)  # capability or file -> packages
for n in sizes:
    provides[n].add(n)
for p in rows("provides.tsv"):
    if len(p) > 1:
        provides[p[1]].add(p[0])
files = collections.defaultdict(list)
for p in rows("files.tsv"):
    if len(p) > 1:
        files[p[0]].append(p[1])
        provides[p[1]].add(p[0])
requires = collections.defaultdict(list)  # package -> [capability]
for p in rows("requires.tsv"):
    if len(p) < 3:
        continue
    try:
        flags = int(p[1])
    except ValueError:
        flags = 0
    cap = p[2]
    if flags & SCRIPT_FLAGS or cap.startswith(("rpmlib(", "(")):
        continue
    requires[p[0]].append(cap)

if ROOT_PACKAGE not in sizes:
    sys.exit("select-root: %s is not installed in the image" % ROOT_PACKAGE)
always = [p for p in ALWAYS_PACKAGES if p in sizes]
for p in ALWAYS_PACKAGES:
    if p not in sizes:
        print("select-root: note: always-kept package %s is not in the image" % p)
# The closure starts at podman and at the always-kept packages (git-core needs libcurl, and so on).
closure, parent, todo = {ROOT_PACKAGE, *always}, {ROOT_PACKAGE: None}, [ROOT_PACKAGE, *always]
for p in always:
    parent.setdefault(p, None)
while todo:
    pkg = todo.pop()
    for cap in requires[pkg]:
        for prov in provides.get(cap, ()):
            if prov not in closure:
                closure.add(prov)
                parent[prov] = pkg
                todo.append(prov)
packages = closure


def pruned(path):
    return any(path == d or path.startswith(d + "/") for d in PRUNE)


def present(path):
    return os.path.lexists(stock + path)


def canon(path):
    """The path with its folders resolved inside the stock tree (rpm lists /lib64/x where /lib64 is a link to usr/lib64), so tar
    never writes through a link. The last part stays as it is: a link itself is kept as a link."""
    parent, base = os.path.split(path)
    real = os.path.realpath(stock + parent)
    if real.startswith(stock):
        parent = real[len(stock):] or "/"
    return os.path.join(parent, base)


chosen = {}  # path -> label (the package, or where it came from)
for pkg in sorted(packages):
    for path in files[pkg]:
        if not pruned(path) and present(path):
            chosen.setdefault(canon(path), pkg)
for d in ALWAYS_DIRS:
    if not present(d):
        print("select-root: note: %s is not in the image" % d)
        continue
    chosen.setdefault(canon(d), "(always) " + d)
    if os.path.islink(stock + d):
        continue
    for base, dirs, names in os.walk(stock + d):
        for n in dirs + names:
            chosen.setdefault(os.path.join(base, n)[len(stock):], "(always) " + d)
for g in ALWAYS_GLOBS:
    for m in glob.glob(stock + g):
        chosen.setdefault(canon(m[len(stock):]), "(always) " + g)
for m in MUST_EXIST:
    if m not in chosen:
        sys.exit("select-root: %s would not be in the root" % m)

# Parent folders of everything chosen (a package lists only its own folders), so tar creates them with their modes.
paths = set(chosen)
for p in list(paths):
    d = os.path.dirname(p)
    while d not in ("/", "") and d not in paths:
        paths.add(d)
        chosen.setdefault(d, "(folder)")
        d = os.path.dirname(d)
with open(out, "w", encoding="utf-8") as f:
    f.write("".join(p.lstrip("/") + "\n" for p in sorted(paths)))

per = collections.Counter()
total = 0
for p, label in chosen.items():
    try:
        st = os.lstat(stock + p)
    except OSError:
        continue
    if os.path.isfile(stock + p) and not os.path.islink(stock + p):
        per[label] += st.st_size
        total += st.st_size
lines = ["engine root: %d files, %.1f MB of file data (packages in the closure of %s: %d, always kept: %d)" %
         (len(paths), total / 1e6, ROOT_PACKAGE, len(closure), len(set(always)))]
lines.append("%10s  %s" % ("MB", "package or source (top 40)"))
for label, n in per.most_common(40):
    pulled = ""
    if label in always:
        pulled = "  (always kept)"
    elif parent.get(label):
        pulled = "  (required by %s)" % parent[label]
    lines.append("%10.1f  %s%s" % (n / 1e6, label, pulled))
lines.append("closure of %s: %s" % (ROOT_PACKAGE, " ".join(sorted(closure))))
dropped = [p for p in sizes if p not in packages]
lines.append("not in the root (%d packages, %.0f MB installed): %s" % (len(dropped), sum(sizes[p] for p in dropped) / 1e6, " ".join(sorted(dropped))))
text = "\n".join(lines)
print(text)
if summary:
    with open(summary, "a", encoding="utf-8") as f:
        f.write("```\n" + text + "\n```\n")
