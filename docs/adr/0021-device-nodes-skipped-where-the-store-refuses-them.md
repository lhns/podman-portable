# 0021. Device nodes are skipped where the store refuses them

- Status: Accepted (owner, 2026-12-10)
- Date: 2026-12-09

## Context
Some base images ship device nodes in a layer: the OpenSearch 2.19.8 image's Amazon Linux base layer has `dev/console`, `dev/null`, `dev/random`, `dev/urandom` and `dev/zero` (char 5:1, 1:3, 1:8, 1:9, 1:5). On the Linux engine the store is a host folder on a directfs gofer mount. gVisor's directfs `mknod` creates only regular files and overlay whiteouts (char 0:0) there and returns EPERM for any other device: the rootless sandbox's host user cannot hold one, and a host device node would be a way out. c/storage's unpack (`extractTarFileEntry`) returns that EPERM, so the pull failed with "unpacking failed (error: exit status 1; output: operation not permitted)" (node engine-linux-pull-unpack-eperm). The Windows engine keeps device nodes as metadata (gvisor-windows ADR 0007) and was not affected.

Stock rootless Podman never creates these nodes: c/storage skips block and char devices when it runs in a user namespace, and the runtime mounts its own `/dev` in every container. Inside the sandbox Podman sees a full uid map, so that check does not fire. Podman 6.2.0 has no setting for this.

## Decision
`engine/podman-device-nodes.patch` changes `extractTarFileEntry`, and `engine/build-podman.sh` applies it beside the ADR 0018 and 0020 patches: when creating a block or char device fails with EPERM, the entry is skipped with a debug log, as in a user namespace. Other errors still fail the unpack. Fifos are unchanged (gVisor keeps them in memory).

## Consequences
- Such images pull and run on the Linux engine; their containers have the runtime's `/dev`, as under stock rootless Podman.
- On the Linux engine a layer's device nodes are not in the store: an image committed or pushed from it lacks them, as with stock rootless Podman. The Windows engine still keeps them.
- Keeping them would need gVisor to emulate device nodes on Linux gofer mounts (a regular file with the type in a private xattr, like ADR 0041's owners); not done.
- The patch is carried, like ADR 0018's and 0020's, and rebased when it stops applying after an `engine/IMAGE` bump.
