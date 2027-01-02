// The web servers of the computer, looked at from a device over the connection it has. The cases of
// clients/Tests/AgentTermHostTests/Files/WebTunnelTests.swift.
import assert from 'node:assert/strict';
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';
import { after, before, test } from 'node:test';

import { Host, cmdSession, sleep } from './client.mjs';

const kWindow = 256 * 1024;
const kPiece = 32 * 1024;
const kMostOpen = 64;
const kGet = 'GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n';
const kLarge = Buffer.from(Uint8Array.from({ length: 3_000_000 }, (_, at) => at * 7 + (at >> 9)));

let host;
let window;
let phone;
let token;

before(async () => {
  host = await Host.start();
  window = await host.window();
  ({ phone, token } = await host.pair(window));
});
after(() => host.stop());

/** A server of the test's, closed with it, and its port. */
async function serve(t, server, address = '127.0.0.1') {
  const open = new Set();
  server.on('connection', (socket) => {
    open.add(socket);
    socket.on('error', () => {});
    socket.on('close', () => open.delete(socket));
  });
  await new Promise((resolve) => server.listen(0, address, resolve));
  t.after(() => {
    server.close();
    for (const socket of open) socket.destroy();
  });
  return { port: server.address().port, open };
}
const page = (body) => http.createServer((_, answer) => answer.end(body));

let opened = 0;
function open(port, text) {
  opened += 1;
  phone.send('tunnelOpen', { id: opened, port });
  // At once, before there is a connection.
  if (text) phone.sendFrame(4, opened, text);
  return opened;
}
const closed = (id) => phone.next('tunnelClosed', (body) => body.id === id, 20_000);
/** What a server answered, without its head. */
function body(id) {
  const all = phone.through(id);
  return all.subarray(all.indexOf('\r\n\r\n') + 4);
}
async function web(port) {
  opened += 1;
  const id = opened;
  phone.send('openWeb', { id, port });
  return phone.next('web', (answer) => answer.id === id, 20_000);
}

test('a page comes whole, several at once, and so does an upload', async (t) => {
  const { port } = await serve(t, page(kLarge));
  assert.equal((await web(port)).problem, undefined);
  const ids = [open(port, kGet), open(port, kGet), open(port, kGet)];
  for (const id of ids) {
    await closed(id);
    assert.ok(body(id).equals(kLarge), `${body(id).length} came`);
    assert.ok(phone.tunnels.get(id).every((piece) => piece.length <= kPiece));
  }

  let uploaded;
  const { port: taking } = await serve(
    t,
    http.createServer(async (request, answer) => {
      const parts = [];
      for await (const part of request) parts.push(part);
      uploaded = Buffer.concat(parts);
      answer.end('ok');
    }),
  );
  const upload = Buffer.concat([Buffer.from(`POST / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\nContent-Length: ${kLarge.length}\r\n\r\n`), kLarge]);
  const id = open(taking);
  let untaken = 0;
  for (let at = 0; at < upload.length; ) {
    while (untaken >= kWindow) untaken -= (await phone.next('tunnelTook', (told) => told.id === id)).bytes;
    const piece = upload.subarray(at, at + Math.min(kPiece, kWindow - untaken));
    phone.sendFrame(4, id, piece);
    at += piece.length;
    untaken += piece.length;
  }
  await closed(id);
  assert.ok(uploaded.equals(kLarge));
  assert.equal(body(id).toString(), 'ok');
});

test('what is not taken is not sent on', async (t) => {
  const { port } = await serve(t, page(Buffer.alloc(2_000_000)));
  t.after(() => (phone.takes = true));
  phone.takes = false;
  const id = open(port, kGet);
  const count = (least) => phone.until(() => (phone.through(id).length >= least ? true : undefined), `${least} of connection ${id}, of which ${phone.through(id).length} came`);
  await count(kWindow);
  await sleep(500);
  assert.equal(phone.through(id).length, kWindow);
  phone.send('tunnelTook', { id, bytes: 100_000 });
  await count(kWindow + 100_000);
  // Closed by the device, it goes on no more, whatever is said of it.
  phone.send('tunnelClose', { id });
  phone.send('tunnelTook', { id, bytes: 100_000 });
  await sleep(500);
  assert.equal(phone.through(id).length, kWindow + 100_000);
});

test('a server on the other loopback address is reached', async (t) => {
  const { port } = await serve(t, page('vite'), '::1');
  assert.equal((await web(port)).problem, undefined);
  const id = open(port, kGet);
  await closed(id);
  assert.equal(body(id).toString(), 'vite');
});

test('what is not reached is said, and no connection outlives the device’s', async (t) => {
  const gone = net.createServer();
  await new Promise((resolve) => gone.listen(0, '127.0.0.1', resolve));
  const { port: nobodys } = gone.address();
  await new Promise((resolve) => gone.close(resolve));
  assert.equal((await web(nobodys)).problem, `Nothing answers on port ${nobodys} of ${os.hostname()}. Is the server running?`);
  assert.deepEqual([(await web(0)).problem, (await web(host.port)).problem], ['Nothing answers on port 0 of this computer. Is the server running?', "That port is AgentTerm's own."]);
  for (const port of [host.port, nobodys, 0, 99_999]) await closed(open(port));

  const { port, open: kept } = await serve(t, net.createServer());
  const until = async (count) => {
    for (let look = 0; look < 200 && kept.size !== count; look += 1) await sleep(50);
    assert.equal(kept.size, count);
  };
  const ids = Array.from({ length: kMostOpen + 2 }, () => open(port));
  await closed(ids.at(-1));
  await closed(ids.at(-2));
  await until(kMostOpen);
  await phone.close();
  await until(0);
  phone = await host.reach(token);
});

test('the other ports of the sessions are told, and no others', async (t) => {
  const { port } = await serve(t, page('page'));
  const { port: strange } = await serve(t, page('strange'));
  const { info } = await cmdSession(window, { cwd: host.home });
  window.type(info.id, `"${process.execPath}" -e "require('net').createServer().listen(0,'127.0.0.1',function(){console.log('listens on '+this.address().port+'.')})"\r`);
  const other = Number(await window.until(() => window.plain(info.id).match(/listens on (\d+)\./)?.[1], 'it listens', 20_000));
  assert.notEqual(other, strange);
  assert.deepEqual((await web(port)).ports, [other]);
  // The one that is opened is not among the others.
  assert.deepEqual((await web(other)).ports, []);
  window.send('kill', { session: info.id });
});
