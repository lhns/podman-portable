#!/bin/sh
# Prints every UDP datagram that reaches port 5353 (to the container's log); needs python3.
cat > /tmp/u.py <<'PY'
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(('0.0.0.0', 5353))
print('ready', flush=True)
while True:
    print(s.recvfrom(100)[0].decode(), flush=True)
PY
exec python3 -u /tmp/u.py
