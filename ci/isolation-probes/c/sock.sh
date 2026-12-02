v=absent; for p in /run/podman/podman.sock /var/run/docker.sock; do [ -e "$p" ] && v=present; done; R socket $v
