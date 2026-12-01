# In $APP (the share copy, after npm ci): .bin symlinks, exec bits, jest.
cd "$APP" || exit 1
if [ -L node_modules/.bin/tsc ]; then echo "BIN symlink yes target $(readlink node_modules/.bin/tsc)"; else echo "BIN symlink no"; fi
echo "BIN mode $(stat -c %A node_modules/typescript/bin/tsc)"
v=$(node_modules/.bin/tsc --version 2>&1); echo "BIN tsc exit $? [$v]"
v=$(node_modules/.bin/eslint --version 2>&1); echo "BIN eslint exit $? [$v]"
npx jest --ci >/tmp/jest.log 2>&1; rc=$?
tail -n 12 /tmp/jest.log
echo "JEST exit $rc"
exit 0
