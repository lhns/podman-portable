#!/usr/bin/env bash
# ENGINE_CTL of the Linux acceptance: the harness asks for "restart" and waits until the engine answers again.
# Env: EXE (podman-portable), SHARE_DIR
set -eu
case "${1:-}" in
  restart) "$EXE" stop; "$EXE" start --share "$SHARE_DIR" ;;
  *) echo "usage: $0 restart" >&2; exit 2 ;;
esac
