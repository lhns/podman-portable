#!/usr/bin/env bash
# The sqlite workload's cases on Linux, for the control of node engine-sqlite-rollback-lock: linux.sh <label> <share dir>
# with PODMAN (a podman command: stock, or the remote client of podman-portable's Linux engine). The share dir is a host
# folder mounted into the containers at the same path. Prints "SQL <label> <case> <output>" lines.
set -u
label=$1; share=$2; P=${PODMAN:-podman}
img=docker.io/library/python:3.12-slim
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
mkdir -p "$share/sq/db" && cp "$here"/sqlw.py "$here"/tmpfs.sh "$here"/steps.py "$here"/diag.sh "$share/sq/"
$P pull -q $img >/dev/null || { echo "SQL $label pull FAILED"; exit 1; }
tools=(-v "$share/sq:/tools:ro")
out() { echo "SQL $label $1 $(echo "$2" | tr '\n' ' ' | sed 's/  */ /g')"; }
vol=sqlctl-vol; $P volume rm -f $vol >/dev/null 2>&1; $P volume create $vol >/dev/null
two() { # case db mode txn mount...
  local c=$1 db=$2 mode=$3 txn=$4; shift 4
  $P run --rm "${tools[@]}" "$@" $img python /tools/sqlw.py init /d/$db $mode >/dev/null
  local t0=$(date +%s)
  $P run --rm "${tools[@]}" "$@" $img python /tools/sqlw.py write /d/$db $mode 2000 A $txn > $tmp/wa.txt 2>&1 & local a=$!
  $P run --rm "${tools[@]}" "$@" $img python /tools/sqlw.py write /d/$db $mode 2000 B $txn > $tmp/wb.txt 2>&1 & local b=$!
  wait $a; local ra=$?; wait $b; local rb=$?
  out "$c" "$(( $(date +%s) - t0 )) s exits $ra,$rb $(cat $tmp/wa.txt) / $(cat $tmp/wb.txt) / $($P run --rm "${tools[@]}" "$@" $img python /tools/sqlw.py check /d/$db $mode)"
}
two delete-two-writers-share delete.db DELETE immediate -v "$share/sq/db:/d"
two delete-autocommit-share delete-auto.db DELETE auto -v "$share/sq/db:/d"
two wal-two-writers-share wal.db WAL immediate -v "$share/sq/db:/d"
two delete-two-writers-volume delete.db DELETE immediate -v "$vol:/d"
for h in 0 15; do
  t0=$(date +%s)
  o=$($P run --rm "${tools[@]}" --tmpfs /d:size=256m $img sh /tools/tmpfs.sh /d/t.db DELETE immediate 1000 $h 2>&1)
  out hold-$h-ms-tmpfs-two-writers "$(( $(date +%s) - t0 )) s $o"
done
out commit-cost-share "$($P run --rm "${tools[@]}" -v "$share/sq/db:/d" $img sh /tools/diag.sh /d 500 2>&1)"
out commit-cost-volume "$($P run --rm "${tools[@]}" -v "$vol:/d" $img sh /tools/diag.sh /d 500 2>&1)"
out commit-cost-tmpfs "$($P run --rm "${tools[@]}" --tmpfs /d:size=256m $img sh /tools/diag.sh /d 500 2>&1)"
$P volume rm -f $vol >/dev/null 2>&1
