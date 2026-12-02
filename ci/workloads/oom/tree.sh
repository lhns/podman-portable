# The engine's cgroup tree (bind-mounted read-only at /h): memory.current of /libpod_parent.
echo "PARENT $(cat /h/libpod_parent/memory.current 2>&1)"
