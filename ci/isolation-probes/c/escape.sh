# symlinks made by the container: where do they lead?
ln -s 'C:\Windows' /share/wl 2>/dev/null
ln -s ../../../../../.. /share/up 2>/dev/null
for n in wl up; do
  o=$(ls -1 /share/$n/ 2>&1); rc=$?
  if [ $rc != 0 ]; then v=$(etok "$o"); elif echo "$o$(ls -1 /share/$n/tmp 2>/dev/null)" | grep -qxE 'Windows|Users|Program Files|isoout'; then v=host-names; else v=guest-only; fi
  R $n "$v"
  R list-$n "$(echo "$o" | head -12 | tr '\n' ' ')"
done
o=$(ln /etc/hostname /share/hl2 2>&1) && R hl2 ok || R hl2 "$(etok "$o") $(echo "$o" | cut -c1-90)"
