#!/bin/bash
# Starts the containers whose restart policy asks for it once the engine is up, as Linux does at boot with
# podman-restart.service (Podman 6.2.0, contrib/systemd/system/podman-restart.service.in):
#   ExecStart=podman $LOGGING start --all --filter should-start-on-boot=true      (LOGGING=--log-level=info)
# The filter matches restart policy always, and unless-stopped containers the user did not stop. Without systemd nothing
# runs that unit, so these containers stayed exited after every engine start.
# Runs once, in the background beside the service; a container that fails to start is logged and never blocks the engine.
# Log lines "restart-on-start ..." go to stderr, i.e. the engine log.
log() { echo "restart-on-start $(date +%T.%3N) $*" >&2; }
# The service answers: the socket exists and a podman call works (the first call refreshes the state after the restart).
for ((i = 0; i < 120; i++)); do
  [[ -S /run/podman/podman.sock ]] && podman info >/dev/null 2>&1 && break
  sleep 1
done
log "engine answers after $i s"
out=$(podman --log-level=info start --all --filter should-start-on-boot=true 2>&1); rc=$?
log "podman start --all --filter should-start-on-boot=true: rc=$rc $(echo "$out" | head -c 1000 | tr '\n' ' ')"
exit 0
