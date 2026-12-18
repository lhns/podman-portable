# Run with --pid host in the engine: counts the engine's processes in state Z (zombies) and all processes, and names the zombies'
# commands and parents. Prints "ZOMBIES <zombies> <processes> [comm(ppid) ...]".
z=0; n=0; who=""
for f in /proc/[0-9]*/stat; do
  l=$(cat "$f" 2>/dev/null) || continue
  n=$((n + 1))
  c=${l#*(}; c=${c%%)*}; r=${l##*) }
  set -- $r
  if [ "$1" = Z ]; then z=$((z + 1)); [ $z -le 5 ] && who="$who $c($2)"; fi
done
echo "ZOMBIES $z $n [${who# }]"
