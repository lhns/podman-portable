o=$(timeout "$1" dd if=/dev/zero of=/fill bs=1M 2>&1); rc=$?
if [ $rc = 124 ] || [ $rc = 143 ]; then R res timeout; else R res "$(etok "$o")"; fi
