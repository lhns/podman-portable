# 0007. This repo keeps its own tech tree

- Status: Accepted (owner decision)
- Date: 2026-11-29

## Context
The roadmap lived in gvisor-windows' tree, including work whose commits land here (short names, the first-run unpack, release assets, Linux distributions).

## Decision
A node lives in the repo where its commits land. podman-portable has `tech-tree.yaml`, `docs/roadmap/nodes.yaml` and `docs/roadmap.md`, built and checked with the `lhns/design-skills` tech-tree scripts; CI runs the check. gvisor-windows keeps one link node (`workloads-portable-bundle`), and this tree has one node for the pinned runsc (`engine-runsc-pinned`). The schema has no edges across trees; links are URLs in evidence.

## Consequences
- A change here updates this tree in the same push.
- Work on runsc itself stays in gvisor-windows' tree and reaches this one only through a pin bump.
