# Probe for the memory-limit ADR: the engine's cgroup2 tree, bind-mounted read-only at /h.
echo "root controllers=$(cat /h/cgroup.controllers 2>&1) subtree=$(cat /h/cgroup.subtree_control 2>&1)"
find /h -name memory.max 2>/dev/null | head -40 | while read f; do
  d=${f%/memory.max}
  echo "${d#/h} max=$(cat $f) cur=$(cat $d/memory.current 2>&1) procs=$(wc -l < $d/cgroup.procs 2>/dev/null) sub=$(cat $d/cgroup.subtree_control 2>&1)"
done
