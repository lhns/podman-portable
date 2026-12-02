ip=$(ip -4 -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
[ -z "$ip" ] && ip=$(hostname -i 2>/dev/null | awk '{print $1}')
echo "$ip" > /tmp/ip
while true; do echo hi | nc -l -p 8080; done
