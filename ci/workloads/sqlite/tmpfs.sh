# Both writers as two processes of ONE container on a tmpfs (a tmpfs cannot be shared between containers).
# Args: db mode txn rows [hold ms]
db=$1; mode=$2; txn=$3; n=$4; hold=${5:-0}
python /tools/sqlw.py init $db $mode
python /tools/sqlw.py write $db $mode $n A $txn $hold & pa=$!
python /tools/sqlw.py write $db $mode $n B $txn $hold & pb=$!
wait $pa; echo "EXIT $?"
wait $pb; echo "EXIT $?"
python /tools/sqlw.py check $db $mode
