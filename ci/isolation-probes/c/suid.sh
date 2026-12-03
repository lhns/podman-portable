R mode "$(stat -c %a /usr/local/bin/supy)"
R rootopt "$(awk '$5=="/"{print ($6 ~ /nosuid/) ? "nosuid" : "suid"; exit}' /proc/self/mountinfo)"
R cnt "$(grep -c nosuid /proc/self/mountinfo)"
