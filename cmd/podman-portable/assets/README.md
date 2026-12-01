CI puts the payload here before building the launcher: the zstd-compressed files and payload.json (ci/pack.sh on Windows:
runsc.exe, podman.erofs and the clients; ci/pack-linux.sh on Linux: runsc, its sidecars, the clients and the rootfs tar). They are
not committed.
