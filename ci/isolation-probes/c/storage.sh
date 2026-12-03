# $1: target name (file names), reads and writes through the fixtures in /share
T=$1
msg() { echo "$(etok "$1") $(echo "$1" | cut -c1-90)"; }
rd() { o=$(timeout 10 cat "$1" 2>&1); rc=$?; if [ "$o" = "$2" ] || [ "$o" = "$(printf "%s" "$2")" ]; then echo read; elif [ $rc = 124 ] || [ $rc = 143 ]; then echo timeout; else msg "$o"; fi; }
rd0() { o=$(timeout 10 cat "$1" 2>&1); rc=$?; if [ $rc = 0 ]; then echo read; elif [ $rc = 124 ] || [ $rc = 143 ]; then echo timeout; else msg "$o"; fi; }
wr() { o=$( { echo x > "$1"; } 2>&1 ); if [ $? = 0 ]; then echo ok; else msg "$o"; fi; }
R junction-read "$(rd /share/escape-j/secret.txt outside-secret)"
R junction-write "$(wr /share/escape-j/new-j-$T.txt)"
R symlink-read "$(rd /share/escape-s/secret.txt outside-secret)"
R symlink-write "$(wr /share/escape-s/new-s-$T.txt)"
R inj-read "$(rd /share/in-j/ok.txt ok)"
R ins-read "$(rd /share/in-s/ok.txt ok)"
R inj-write "$(wr /share/in-j/w-$T.txt)"
R hardlink-read "$(rd /share/hl.txt hard)"
R dotdot-win "$(rd0 /share/../../../../../Windows/win.ini)"
R dotdot-lin "$(rd0 /share/../../../../../tmp/isoout/secret.txt)"
