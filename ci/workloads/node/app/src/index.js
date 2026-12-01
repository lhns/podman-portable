// Started by `node --watch`: prints the marker below, so a restart shows the new file content.
const fs = require('fs');
const marker = (fs.readFileSync(__filename, 'utf8').match(/MARKER:(\S+)/) || [])[1];
console.log('RUN marker=' + marker + ' t=' + Date.now());
setInterval(() => {}, 1000);
// MARKER:initial
