# Cost of one commit in a folder: diag.sh <dir> [rows]. One writer in rollback-journal (DELETE) and WAL mode, then the
# DELETE commit's file operations step by step (steps.py).
d=$1; n=${2:-500}
for m in DELETE WAL; do
  rm -f $d/solo.db*
  python /tools/sqlw.py init $d/solo.db $m >/dev/null && python /tools/sqlw.py write $d/solo.db $m $n A immediate | sed "s/^/SOLO $m /"
done
rm -f $d/solo.db*
python /tools/steps.py $d 300
