import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { after, before, test } from 'node:test';

import { Client, Host, cmdSession, kSize, sleep } from './client.mjs';

let host;
let window;
const kLocal = '127.0.0.2';
const kTailscale = '127.0.0.3';

before(async () => {
  host = await Host.start({ environment: { AGENTTERM_LOCAL_ADDRESS: kLocal, AGENTTERM_TAILSCALE_ADDRESS: kTailscale } });
  window = await host.window();
});
after(() => host.stop());

/** What the host does with a client: `closed`, or the first message it sends. */
async function answerTo(address, act) {
  const client = await Client.open(host.port, { host: address });
  act(client);
  const first = await Promise.race([client.closed.then(() => 'closed'), client.next('error').then((body) => body._0, () => 'closed')]);
  await client.closed;
  return first;
}

test('a client is told what the host has, in the order the apps expect', async () => {
  const client = await Client.open(host.port);
  client.send('hello', { token: host.token, client: 'AgentTerm Dev' });
  await client.next('devices', () => true);
  const welcome = client.heard[0];
  assert.equal(welcome.name, 'welcome');
  assert.equal(welcome.body.version, 47);
  assert.ok(welcome.body.host.length > 0 && welcome.body.release.length > 0);
  assert.deepEqual(client.heard.slice(0, 9).map((message) => message.name), ['welcome', 'sessions', 'failures', 'folders', 'tabLayout', 'keepAwake', 'keepAwakeOptions', 'macInUse', 'shellSettings']);
  await client.close();
});

test('the wrong token, no greeting and things that are no message get nothing', async () => {
  assert.equal(await answerTo('127.0.0.1', (client) => client.send('hello', { token: 'wrong', client: 'x' })), 'invalid token');
  assert.equal(await answerTo('127.0.0.1', (client) => client.sendText('not json')), 'malformed message');
  assert.equal(await answerTo('127.0.0.1', (client) => client.send('pair', { code: 'wrong', device: 'x' })), 'invalid pairing code');
  assert.equal(await answerTo('127.0.0.1', (client) => client.send('list')), 'closed');
  await assert.rejects(Client.open(host.port, { secret: 'a code there is not' }), /unknown key/);
});

test('an iPhone pairs on the local network, comes back with its token, and is removed', async () => {
  const { phone, token, device } = await host.pair(window, { name: 'Điện thoại', address: kLocal });
  assert.equal((await phone.next('pushState'))._0.off !== undefined, true);
  const listed = (await window.next('devices', (body) => body._0.some((one) => one.id === device)))._0.find((one) => one.id === device);
  assert.equal(listed.name, 'Điện thoại');
  assert.equal(listed.kind, 'iphone');
  assert.equal(listed.isConnected, true);
  // Of the token only the hash is kept.
  assert.equal(fs.readFileSync(path.join(host.state, 'devices.json'), 'utf8').includes(token), false);

  phone.send('createPairingCode');
  assert.equal((await phone.next('error'))._0, 'not allowed');
  phone.send('routes');
  assert.deepEqual((await phone.next('routes'))._0, [{ way: 'local', host: kLocal }, { way: 'tailscale', host: kTailscale }]);
  await phone.close();

  const back = await host.reach(token, { address: kLocal });
  window.send('revokeDevice', { id: device });
  await back.closed;
  await assert.rejects(host.reach(token, { address: kLocal }), /unknown key/);
});

test('the local network is shut to anything in the open, and Tailscale is not', async () => {
  const { phone, token } = await host.pair(window, { address: kTailscale });
  await phone.close();
  assert.equal(await answerTo(kLocal, (client) => client.send('hello', { token, client: 'x' })), 'closed');
  assert.equal(await answerTo(kLocal, (client) => client.sendFrame(1, 1, 'x')), 'closed');
  const open = await Client.open(host.port, { host: kTailscale });
  open.send('hello', { token, client: 'An iPhone of before', kind: 'iphone' });
  await open.next('welcome');
  // This PC's own token is good on its own address only.
  assert.equal(await answerTo(kTailscale, (client) => client.send('hello', { token: host.token, client: 'x' })), 'invalid token');
  await open.close();
});

test('a code works once, and a changed message ends the connection', async () => {
  window.send('createPairingCode');
  const { code, expiresAt } = await window.next('pairingCode');
  assert.ok(expiresAt > Date.now() / 1000 + 200 && expiresAt < Date.now() / 1000 + 400);
  const first = await Client.open(host.port, { secret: code });
  const second = await Client.open(host.port, { secret: code });
  first.send('pair', { code, device: 'one' });
  await first.next('paired');
  second.send('pair', { code, device: 'two' });
  assert.equal((await second.next('error'))._0, 'invalid pairing code');
  await second.closed;

  first.socket.send(Buffer.alloc(40, 7));
  await first.closed;
});

test('a way that is turned off lets go who came by it', async () => {
  const { phone, token } = await host.pair(window, { address: kLocal });
  window.forget('remoteWays');
  window.send('setRemoteWay', { _0: 'local', on: false });
  await phone.closed;
  const ways = (await window.next('remoteWays', (body) => body._0.some((way) => way.way === 'local' && !way.on)))._0;
  assert.deepEqual(ways.map((way) => [way.way, way.on, way.readiness, way.host]), [['local', false, 'ready', kLocal], ['tailscale', true, 'ready', kTailscale]]);
  await assert.rejects(Client.open(host.port, { host: kLocal }));
  window.send('setRemoteWay', { _0: 'local', on: true });
  await window.next('remoteWays', (body) => body._0.every((way) => way.on));
  await (await host.reach(token, { address: kLocal })).close();
});

test('a phone and the window share a terminal, and the one in use decides its size', async () => {
  const { info } = await cmdSession(window);
  const { phone } = await host.pair(window, { address: kLocal, name: 'My iPhone' });
  await phone.next('sessions', (body) => body._0.some((one) => one.id === info.id));
  phone.send('attach', { session: info.id, size: { cols: 45, rows: 30 }, history: 1000 });
  await phone.next('attached');
  const watching = await phone.next('resized');
  assert.deepEqual([watching.size, watching.driver], [kSize, false]);
  assert.equal(watching.by.name.length > 0, true);
  await phone.shows(info.id, '>');

  phone.type(info.id, 'echo from the phone\r');
  await window.shows(info.id, 'from the phone');
  const taken = await window.next('resized', (body) => !body.driver);
  assert.deepEqual([taken.size, taken.by], [{ cols: 45, rows: 30 }, { name: 'My iPhone', kind: 'iphone' }]);
  window.send('takeControl', { session: info.id, size: kSize });
  assert.deepEqual((await phone.next('resized', (body) => !body.driver)).size, kSize);

  // It lost its connection for a moment: only what it missed is sent.
  const replaying = phone.heard.findLast((message) => message.name === 'replaying') ?? { body: await phone.next('replaying') };
  await sleep(300);
  const start = replaying.body.from;
  const have = start + phone.output.get(info.id).length;
  await phone.close();
  window.type(info.id, 'echo while away\r');
  await window.shows(info.id, 'while away');
  await sleep(300);
  const { phone: other } = await host.pair(window, { address: kLocal });
  other.send('attach', { session: info.id, size: { cols: 45, rows: 30 }, have });
  assert.equal((await other.next('replaying')).from, have);
  await other.next('replayed');
  const missed = other.output.get(info.id).toString();
  assert.ok(missed.includes('while away') && !missed.includes('from the phone'));
  await other.close();
});

// SPEECH-11: the one in use reads the answers aloud, so it is told also when nothing is resized.
test('who drives a session is said though its size stays', async () => {
  const { info } = await cmdSession(window);
  const { phone } = await host.pair(window, { address: kLocal });
  phone.send('attach', { session: info.id, size: kSize, history: 1000 });
  assert.equal((await phone.next('resized')).driver, false);
  await phone.shows(info.id, '>');
  phone.type(info.id, 'echo from the phone\r');
  assert.equal((await phone.next('resized')).driver, true);
  window.type(info.id, 'echo from the window\r');
  assert.equal((await phone.next('resized')).driver, false);
  await phone.close();
});

test('a link printed in a terminal pairs a device', async () => {
  const print = (words, port = host.port) =>
    new Promise((resolve) => {
      const environment = { ...process.env, AGENTTERM_STATE_DIR: host.state, AGENTTERM_PORT: String(port) };
      execFile(path.join(path.dirname(process.env.AGENTTERMD), 'agenttermd-cli.exe'), ['pairing-link', ...words], { env: environment }, (error, out, problem) => resolve({ status: error?.code ?? 0, out: out.trim(), problem }));
    });
  const [whole, local] = [await print(['--name', 'Máy bàn']), await print(['--way', 'local'])];
  assert.equal(whole.status, 0, whole.problem);
  const link = new URL(whole.out);
  assert.deepEqual([link.searchParams.get('host'), link.searchParams.get('way'), link.searchParams.get('also')], [kLocal, 'local', `tailscale:${kTailscale}`]);
  assert.equal(link.searchParams.get('name'), 'Máy bàn');
  const last = new URL(local.out).searchParams;
  assert.equal(last.get('also'), null);

  // The code goes on once the one that asked for it has left.
  const code = last.get('code');
  const phone = await Client.open(host.port, { host: kLocal, secret: code });
  phone.send('pair', { code, device: 'By link', kind: 'iphone' });
  await phone.next('welcome');
  await phone.close();

  const [away, unknown] = await Promise.all([print([], 9), print(['--what', 'x'])]);
  assert.equal(away.status, 1);
  assert.match(away.problem, /does not run on this PC, or not on port 9/);
  assert.equal(unknown.status, 2);
});
