#!/bin/sh
# A tiny web server: GET / answers "sweep". PORT sets the port (default 80).
mkdir -p /www
echo sweep > /www/index.html
exec httpd -f -p "${PORT:-80}" -h /www
