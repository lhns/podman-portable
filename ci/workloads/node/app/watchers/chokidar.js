// usage: node watchers/chokidar.js native|poll ; watches ./src and prints every event
const chokidar = require('chokidar');
const mode = process.argv[2];
const w = chokidar.watch('src', { ignoreInitial: true, usePolling: mode === 'poll', interval: 500 });
w.on('ready', () => console.log('READY ' + mode));
w.on('all', (ev, p) => console.log('EVT ' + mode + ' ' + ev + ' ' + p + ' t=' + Date.now()));
w.on('error', (e) => console.log('ERR ' + mode + ' ' + e));
