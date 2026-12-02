n=$(ps -o args 2>/dev/null | grep -c '[s]leep 4321'); if [ "$n" -gt 0 ]; then R pid visible; else R pid hidden; fi
