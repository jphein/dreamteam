// test-foreign-uid node <account> post PORT: POST /v1/messages to 127.0.0.1:PORT with a fixed body; prints the status
// (or "ERR <code>"). Root-owned, run by the tool; the port is checked there and again here.
'use strict';
const p = process.argv[2];
if (process.argv.length !== 3 || !/^[1-9][0-9]{3,4}$/.test(p) || +p > 65535) { console.error('post: bad port'); process.exit(2); }
const BODY = '{"model":"claude-opus-5","max_tokens":8,"messages":[{"role":"user","content":"hi"}]}';
const r = require('http').request({ host: '127.0.0.1', port: +p, path: '/v1/messages', method: 'POST', headers: { 'content-type': 'application/json' } }, s => { console.log(s.statusCode); s.resume(); });
r.on('error', e => { console.log('ERR', e.code); });
r.end(BODY);
