if getent hosts "$1" >/dev/null 2>&1; then R dns resolved; else R dns unresolved; fi
