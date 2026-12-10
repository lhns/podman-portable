#!/bin/sh
# PID 1 that handles only USR1: proves --stop-signal SIGUSR1 reached it (TERM is ignored).
trap 'echo got-USR1; exit 0' USR1
trap '' TERM
echo ready
while true; do sleep 1 & wait $!; done
