# Symlink chown as root: $1 = volume dir, $2 = share dir. Value: ok | ok-not-kept | errno token | rc<N>.
t() {
  d=$2; rm -rf "$d"
  if ! mkdir -p "$d/sub"; then for n in abs reldang relfile reldir; do R $1.$n mkdir-failed; done; return; fi
  echo x > "$d/target.txt"
  ln -s /etc/hostname "$d/abs"; ln -s ../nonexistent "$d/reldang"; ln -s target.txt "$d/relfile"; ln -s sub "$d/reldir"
  echo y > "$d/file"
  for n in abs reldang relfile reldir file; do
    o=$(chown -h 1234:1234 "$d/$n" 2>&1); rc=$?
    s=$(stat -c %u:%g "$d/$n" 2>&1)
    if [ $rc = 0 ]; then if [ "$s" = 1234:1234 ]; then tok=ok; else tok=ok-not-kept; fi
    else tok=$(etok "$o"); [ "$tok" = fail ] && tok=rc$rc; fi
    R $1.$n "$tok rc=$rc stat=$s $o"
  done
}
t vol "$1/chown"
t share "$2"
ft=$(stat -c %F /etc/ssl/cert.pem 2>&1 | tr ' ' _)
R certpem "$ft ls: $(ls -l /etc/ssl/cert.pem 2>&1) stat: $(stat -c '%F %s %N' /etc/ssl/cert.pem 2>&1)"
rm -rf "$1/etcssl"
cp -a /etc/ssl "$1/etcssl" 2>/dev/null
o=$(chown -hR 100000:100000 "$1/etcssl" 2>&1); rc=$?
if [ $rc = 0 ]; then tok=ok; else tok=$(etok "$o"); [ "$tok" = fail ] && tok=rc$rc; fi
R etcssl "$tok rc=$rc $(echo "$o" | head -3 | tr '\n' ';')"
