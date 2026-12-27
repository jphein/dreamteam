// test-foreign-uid node nobody send-exit PORT: writes the post request on a raw socket to 127.0.0.1:PORT and exits as
// soon as it is written, before any answer; prints "sent". Root-owned, run by the tool; the port is checked there and here.
'use strict';
const p = process.argv[2];
if (process.argv.length !== 3 || !/^[1-9][0-9]{3,4}$/.test(p) || +p > 65535) { console.error('send-exit: bad port'); process.exit(2); }
const BODY = '{"model":"claude-opus-5","max_tokens":8,"messages":[{"role":"user","content":"hi"}]}';
const req = `POST /v1/messages HTTP/1.1\r\nHost: 127.0.0.1:${p}\r\nContent-Type: application/json\r\nContent-Length: ${BODY.length}\r\n\r\n${BODY}`;
const s = require('net').connect(+p, '127.0.0.1', () => { s.write(req, () => { console.log('sent'); process.exit(0); }); });
