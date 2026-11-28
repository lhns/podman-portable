# 0004. The engine pipe name carries the user

- Status: Accepted
- Date: 2026-11-28
- Supersedes: the pipe name in ADR 0001 (`podman-default`)

## Context
Windows named pipes are machine-wide. With the constant `podman-default`, a second user on the same machine would find the first user's pipe and refuse to start an engine of their own.

## Decision
The pipe is `\\.\pipe\podman-<user>-default`: the user name without its domain, with characters outside `[A-Za-z0-9.-]` replaced by `_`. `status` prints it. Everything else from ADR 0001 stays: one engine per user, the pipe open to its owner only.

## Consequences
Two users on one machine each run their own engine and cannot reach each other's (the `isolation` CI job). Tools that hard-coded `podman-default` read the name from `status` instead.
