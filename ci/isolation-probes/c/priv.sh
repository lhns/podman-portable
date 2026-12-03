o=$(ip link add d0 type dummy 2>&1) && R dummy ok || R dummy "$(etok "$o")"
