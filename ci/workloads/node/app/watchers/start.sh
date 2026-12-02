# Runs the three watchers over ./src in one container; everything goes to the container log.
cd /app
node --watch src/index.js &
node watchers/chokidar.js native &
node watchers/chokidar.js poll &
wait
