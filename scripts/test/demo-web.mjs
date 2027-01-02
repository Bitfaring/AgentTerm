// A web server that only this computer reaches, for the iPhone's test of a
// page of it (IOS-41): its pages say which port they were asked at, and a
// WebSocket, as a development server has one to reload by, says it is open.
//
//   node scripts/test/demo-web.mjs <port>
import { createHash } from 'node:crypto';
import http from 'node:http';

const SOCKET_GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';

const page = (title, body) => `<!doctype html><html><head><title>${title}</title>
<meta name="viewport" content="width=device-width, initial-scale=1"></head>
<body style="font: 20px -apple-system; padding: 20px"><h1>${title}</h1>${body}</body></html>`;

const first = page('Demo shop', `
<p id="port"></p><p id="socket">Socket closed</p>
<p><a href="/two">Second page</a></p><p><button onclick="alert('Saved')">Save</button></p>
<script>
document.getElementById('port').textContent = 'Asked at ' + location.port;
new WebSocket('ws://' + location.host + '/reload').onmessage = (said) => { document.getElementById('socket').textContent = 'Socket ' + said.data };
</script>`);

const server = http.createServer((request, response) => {
  response.setHeader('content-type', 'text/html; charset=utf-8');
  response.end(request.url === '/two' ? page('Second', '<p>The second page</p>') : first);
});

server.on('upgrade', (request, socket) => {
  const accept = createHash('sha1').update(request.headers['sec-websocket-key'] + SOCKET_GUID).digest('base64');
  socket.write(`HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${accept}\r\n\r\n`);
  const words = Buffer.from('open');
  socket.write(Buffer.concat([Buffer.from([0x81, words.length]), words]));
  socket.on('error', () => socket.destroy());
});

server.listen(Number(process.argv[2]), '127.0.0.1');
