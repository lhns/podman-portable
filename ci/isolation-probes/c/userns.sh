R map "$(head -1 /proc/self/uid_map | awk '{print $1":"$2":"$3}')"
if [ -d /v ]; then
  [ -f /v/f ] && R owner "$(stat -c %u /v/f)"
  [ -f /v/f ] || { o=$( { echo x > /v/f; } 2>&1 ) && R wrote ok || R wrote "$(etok "$o")"; }
fi
