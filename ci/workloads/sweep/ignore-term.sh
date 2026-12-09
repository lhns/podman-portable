#!/bin/sh
# Ignores TERM, so only the stop timeout's KILL ends it (exit 137).
trap '' TERM
echo ready
while true; do sleep 1 & wait $!; done
