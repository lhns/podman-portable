#!/bin/sh
# registry:2 with htpasswd auth; the htpasswd line comes in the HTPASSWD variable.
mkdir -p /auth
echo $HTPASSWD > /auth/htpasswd
exec registry serve /etc/docker/registry/config.yml
