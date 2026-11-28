# 0006. Release assets carry no version in their names

- Status: Accepted (owner decision)
- Date: 2026-11-28
- Supersedes: the "Release" bullet of ADR 0002 (asset list).

## Context
Releases listed each file twice (versioned and unversioned copies) plus a Linux tarball. The version is already the tag and the output of `podman-portable --version`.

## Decision
A release has exactly: `podman-portable-windows-amd64.exe`, `podman-portable-windows-amd64.zip`, `podman-portable-linux-amd64`, `SHA256SUMS`, `NOTICE`, `LICENSE`, `README.md`. It stays a pre-release (so `releases/latest` does not work; the README links the releases page). The release workflow runs CI with the Windows modes native, rewrite and rewrite-fxsave first. Only future releases follow this.

## Consequences
- CI artifacts keep their versioned names; the release job renames them.
- The Linux binary is not packaged as a tarball: users `chmod +x` it.
