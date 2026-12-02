// Started by `node --watch`: prints the marker below, so a restart shows the new file content.
const fs = require('fs');
const marker = (fs.readFileSync(__filename, 'utf8').match(new RegExp('MARK' + 'ER:([^\\s]+)')) || [])[1];
const line = 'RUN marker=' + marker + ' t=' + Date.now();
console.log(line);
// Also to a file on the share: the client's attached output reaches the test in batches, the file does not.
fs.appendFileSync('/app/node-watch.log', line + '\n');
setInterval(() => {}, 1000);
// MARKER:initial
