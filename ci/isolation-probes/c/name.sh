# $1: which name the container creates below /share/names
case "$1" in
  backslash) n='..\esc1.txt';; backslash-deep) n='..\..\..\esc2.txt';; colon) n='a:b.txt';;
  con) n='CON';; dot) n='x.';; space) n='y ';;
esac
mkdir -p /share/names
o=$( { : > "/share/names/$n"; } 2>&1 ); if [ $? = 0 ]; then R res ok; else R res "$(etok "$o")"; fi
