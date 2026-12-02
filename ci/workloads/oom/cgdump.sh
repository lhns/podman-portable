# Probe for the memory-limit ADR: the container's view of its cgroup.
echo "self: $(tr '\n' ' ' < /proc/self/cgroup)"
echo "mount: $(grep ' /sys/fs/cgroup ' /proc/self/mountinfo)"
echo "ls: $(ls /sys/fs/cgroup | tr '\n' ' ')"
for f in cgroup.controllers cgroup.subtree_control memory.max memory.high memory.current memory.events memory.swap.max pids.max; do
  echo "$f=$(cat /sys/fs/cgroup/$f 2>&1 | tr '\n' ',')"
done
echo "meminfo: $(grep -E '^(MemTotal|MemAvailable)' /proc/meminfo | tr '\n' ' ')"
if [ -d /t ]; then
  b=$(cat /sys/fs/cgroup/memory.current 2>&1)
  dd if=/dev/zero of=/t/f bs=1M count=512 2>/dev/null
  echo "tmpfs 512 MB written: memory.current before=$b after=$(cat /sys/fs/cgroup/memory.current 2>&1)"
fi
