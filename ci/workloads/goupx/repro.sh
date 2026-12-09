# Round 2's build failure in steps, in the golang image: a hard link to a file of the image's lower layer (what dpkg does
# to back up a file it replaces), then (UPGRADE=1) the apt upgrade of liblzma5 itself, a library apt and dpkg have mapped.
# The first link copies liblzma up before apt maps it; mapped-replace.sh links it while it is mapped.
f=$(readlink -f /lib/x86_64-linux-gnu/liblzma.so.5)
ln "$f" "$f.wl-bak" 2>&1; echo "LINK-LOWER rc=$? $f"
ln /usr/local/go/VERSION /usr/local/go/VERSION.wl-bak 2>&1; echo "LINK-LOWER2 rc=$?"
echo x >/tmp/new; ln /tmp/new /tmp/new.bak; echo "LINK-UPPER rc=$?"
if [ "$UPGRADE" = 1 ]; then
  apt-get update >/tmp/apt.log 2>&1
  apt-get install -y --no-install-recommends xz-utils >>/tmp/apt.log 2>&1; echo "APT-UPGRADE rc=$?"
  # dpkg's reason is the line after "error processing archive"; the whole tail, prefixed for the result line.
  tail -n 12 /tmp/apt.log | sed 's/^/APT| /'
fi
