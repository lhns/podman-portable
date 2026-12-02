# MODE=share: npm install (makes the lockfile), delete node_modules, timed npm ci on the share folder $APP.
# MODE=control: the same npm ci in a container-local copy of $APP (without node_modules).
export npm_config_update_notifier=false npm_config_audit=false npm_config_fund=false
now() { date +%s.%N; }
secs() { echo "$1 $2" | awk '{printf "%.1f", $2 - $1}'; }
if [ "$MODE" = control ]; then
  mkdir -p /tmp/app
  (cd "$APP" && tar cf - --exclude=node_modules .) | tar xf - -C /tmp/app
  APP=/tmp/app
fi
cd "$APP" || exit 1
if [ "$MODE" = share ]; then
  t0=$(now); npm install >/tmp/npm-install.log 2>&1; rc=$?
  tail -n 5 /tmp/npm-install.log
  echo "NPM install exit $rc secs $(secs $t0 $(now)) lock $([ -f package-lock.json ] && echo yes || echo no)"
  t0=$(now); rm -rf node_modules; echo "NPM rm-node_modules secs $(secs $t0 $(now))"
fi
t0=$(now)
npm ci >/tmp/npm-ci.log 2>&1; rc=$?
tail -n 8 /tmp/npm-ci.log
echo "NPM ci exit $rc secs $(secs $t0 $(now)) files $(find node_modules | wc -l) bins $(ls node_modules/.bin | wc -l)"
exit 0
