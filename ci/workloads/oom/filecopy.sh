# Writes, copies and reads back a 1 GB file on a volume: page cache, not the container's memory.
set -e
dd if=/dev/zero of=/d/f bs=1M count=1024 2>/dev/null
cp /d/f /d/g
cat /d/f /d/g > /dev/null
echo "FILECOPY ok memory.current $(cat /sys/fs/cgroup/memory.current)"
