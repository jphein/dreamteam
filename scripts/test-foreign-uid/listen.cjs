// test-foreign-uid node nobody listen: an HTTP listener on 127.0.0.1 (a free port). Prints "PORT n", then one line
// "SEEN <x-api-key> <authorization>" ('-' when absent) for each request, which it answers 200. Ends on SIGTERM or after 40 s.
'use strict';
if (process.argv.length !== 2) { console.error('listen: no arguments'); process.exit(2); }
const s = require('http').createServer((q, r) => {
  process.stdout.write('SEEN ' + (q.headers['x-api-key'] || '-') + ' ' + (q.headers.authorization || '-') + '\n');
  q.resume(); r.writeHead(200, { 'content-type': 'application/json' }); r.end('{"accounts":[],"ok":true}');
});
s.listen(0, '127.0.0.1', () => process.stdout.write('PORT ' + s.address().port + '\n'));
setTimeout(() => process.exit(0), 40000);
