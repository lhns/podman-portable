# Runs inside the kafka container (exec): create a topic, produce one message, consume it back; prints PRODUCE/CONSUME markers.
B=/opt/kafka/bin
S=localhost:9092
$B/kafka-topics.sh --bootstrap-server $S --create --if-not-exists --topic wl --partitions 1 --replication-factor 1 >/tmp/t.out 2>&1
echo "TOPIC rc=$?"
echo hello-from-wl | $B/kafka-console-producer.sh --bootstrap-server $S --topic wl >/tmp/p.out 2>&1
echo "PRODUCE rc=$?"
$B/kafka-console-consumer.sh --bootstrap-server $S --topic wl --from-beginning --max-messages 1 --timeout-ms 30000 >/tmp/c.out 2>/tmp/c.err
echo "CONSUME rc=$? msg=$(cat /tmp/c.out)"
tail -n 3 /tmp/t.out /tmp/p.out /tmp/c.err
