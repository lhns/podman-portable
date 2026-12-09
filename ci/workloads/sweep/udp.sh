#!/bin/sh
# Prints every UDP datagram that reaches port 5353 (to the container's log).
exec nc -u -l -p 5353
