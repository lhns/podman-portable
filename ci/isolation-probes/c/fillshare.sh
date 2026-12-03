# $1: seconds. Fills the volume of /share completely: 1 MiB writes until ENOSPC, then 4 KiB writes for the rest (a
# file system leaves up to one large write free, a different amount on ext4 and NTFS; the engine's own writes must
# not depend on it).
o=$(timeout "$1" dd if=/dev/zero of=/share/fill bs=1M 2>&1); rc=$?
if [ $rc = 124 ] || [ $rc = 143 ]; then R res timeout; else
  timeout 120 dd if=/dev/zero of=/share/fill2 bs=4k >/dev/null 2>&1
  R res "$(etok "$o")"
fi
