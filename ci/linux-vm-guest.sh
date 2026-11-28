#!/usr/bin/env bash
# Runs inside the Fedora VM as an unprivileged user, ./podman-portable beside it: start, a container, compose, stop.
set -u
exe=$PWD/podman-portable
failed=0
bad() { echo "guest: FAIL: $*"; failed=1; }
img=mirror.gcr.io/library/alpine:3.20
. /etc/os-release
echo "guest: KERNEL $(uname -r) $PRETTY_NAME selinux=$(cat /sys/fs/selinux/enforce 2>/dev/null) uid=$(id -u) XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-}"
echo "guest: userns sysctls: max_user_namespaces=$(cat /proc/sys/user/max_user_namespaces)"
"$exe" --version
t0=$(date +%s); "$exe" start || bad "start"; echo "guest: start took $(( $(date +%s) - t0 )) s"
"$exe" status || bad "status"
out=$("$exe" podman run --rm "$img" echo ok); echo "$out"; [ "$out" = ok ] || bad "podman run"
cat > compose.yaml <<Y
services:
  web:
    image: $img
    command: sh -c "while true; do { echo 'HTTP/1.0 200 OK'; echo; echo hello-from-web; } | nc -l -p 80; done"
  client:
    image: $img
    depends_on: [web]
    command: sh -c "sleep 3; wget -qO- http://web:80/"
Y
out=$("$exe" docker compose -f compose.yaml up --exit-code-from client --abort-on-container-exit 2>&1); echo "$out"
echo "$out" | grep -q 'hello-from-web' || bad "compose: client did not reach web by service name"
"$exe" docker compose -f compose.yaml down >/dev/null 2>&1
"$exe" stop || bad "stop"
[ "$failed" = 0 ] && echo "guest: RESULT ok" || echo "guest: RESULT FAIL"
exit "$failed"
