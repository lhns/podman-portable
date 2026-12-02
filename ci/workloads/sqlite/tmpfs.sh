# Both writers as two processes of ONE container on a tmpfs (a tmpfs cannot be shared between containers).
# Args: db mode txn rows
db=$1; mode=$2; txn=$3; n=$4
python /tools/sqlw.py init $db $mode
python /tools/sqlw.py write $db $mode $n A $txn & pa=$!
python /tools/sqlw.py write $db $mode $n B $txn & pb=$!
wait $pa; echo "EXIT $?"
wait $pb; echo "EXIT $?"
python /tools/sqlw.py check $db $mode
