import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { after, before, test } from 'node:test';

import { Host, cmdSession, kCmd, kSize, sleep } from './client.mjs';

let host;
let window;

before(async () => {
  host = await Host.start();
  window = await host.window();
});
after(() => host.stop());

const slashes = (file) => file.replaceAll('\\', '/');

test('a shell runs, in its folder, and ends', async () => {
  const folder = path.join(host.home, 'Dự án');
  fs.mkdirSync(folder);
  const { info, answered } = await cmdSession(window, { cwd: folder });
  assert.equal(answered, 7);
  assert.equal(info.title, 'Command Prompt');
  assert.equal(info.cwd, slashes(folder));
  assert.equal(info.running, false);
  window.type(info.id, 'echo tiếng Việt & set TERM_PROGRAM\r');
  await window.shows(info.id, 'tiếng Việt');
  await window.shows(info.id, 'TERM_PROGRAM=AgentTerm');

  // A program at work in it is asked about before it is closed.
  window.type(info.id, 'ping -n 30 127.0.0.1\r');
  await window.next('sessions', (body) => body._0.find((one) => one.id === info.id)?.running === true);
  window.type(info.id, '\x03');
  await window.next('sessions', (body) => body._0.find((one) => one.id === info.id)?.running === false);

  window.type(info.id, 'exit 3\r');
  assert.deepEqual(await window.next('exited'), { session: info.id, status: 3 });
  await window.next('sessions', (body) => !body._0.some((one) => one.id === info.id));
});

test('PowerShell starts, and what is to be typed waits for its prompt', async () => {
  window.forget('shellSettings');
  window.send('setShellSettings', { _0: { startup: '$first = 40 + 2' } });
  const { loginShell, shells } = await window.next('shellSettings');
  assert.ok(shells.includes(loginShell) && shells.some((shell) => shell.toLowerCase() === kCmd.toLowerCase()), shells.join());
  window.send('create', { _0: { size: kSize, typed: 'echo "is $first"' } });
  const { _0: info } = await window.next('attached');
  assert.equal(info.title, 'PowerShell');
  await window.shows(info.id, 'is $first', 30_000);
  await sleep(500);
  assert.ok(!window.plain(info.id).includes('is 42'), 'it was run without Return');
  window.type(info.id, '\r');
  await window.shows(info.id, 'is 42');
  window.send('kill', { session: info.id });
  await window.next('exited');
});

test('a command that cannot be started is refused to the one that asked', async () => {
  window.send('setShellSettings', { _0: { program: 'C:/nothing.exe', startup: '' } });
  assert.equal((await window.next('error'))._0, 'C:/nothing.exe is not a program that can be run: the shell was not changed.');
  window.send('attach', { session: 999, size: kSize });
  assert.equal((await window.next('error'))._0, 'no such session');
  window.send('create', { _0: { size: kSize, command: 'exit 5' } });
  const { _0: info } = await window.next('attached');
  assert.equal(info.title, 'exit');
  assert.equal((await window.next('exited', (body) => body.session === info.id, 20_000)).status, 5);
});

test('closing a session ends what runs in it', async () => {
  const { info } = await cmdSession(window);
  window.type(info.id, 'ping -n 60 127.0.0.77\r');
  await window.shows(info.id, 'Pinging');
  const running = () => spawnSync('powershell', ['-NoProfile', '-Command', "@(Get-CimInstance Win32_Process -Filter \"Name='PING.EXE'\" | Where-Object CommandLine -like '*127.0.0.77*').Count"]).stdout.toString().trim();
  assert.equal(running(), '1');
  window.send('kill', { session: info.id });
  await window.next('exited', (body) => body.session === info.id);
  assert.equal(running(), '0');
});

test('a long output comes whole and in order, and a client that attaches sees the end of it', async () => {
  const { info } = await cmdSession(window);
  window.type(info.id, 'for /L %i in (1,1,5000) do @echo line-%i-end\r');
  await window.shows(info.id, 'line-5000-end', 40_000);
  const other = await host.window();
  other.send('attach', { session: info.id, size: kSize, history: 100 });
  const { above, from } = await other.next('replaying');
  assert.ok(above > 4900, `it keeps ${above} lines above`);
  assert.ok(from > 0);
  await other.next('replayed');
  const replay = other.output.get(info.id).toString();
  const lines = [...replay.matchAll(/line-(\d+)-end/g)].map((match) => Number(match[1]));
  assert.equal(lines.at(-1), 5000);
  assert.ok(lines.length > 100 && lines.length < 130, `${lines.length} lines`);
  assert.deepEqual(lines, lines.map((_, index) => lines[0] + index));
  // Live output follows it.
  window.type(info.id, 'echo after-that\r');
  await other.shows(info.id, 'after-that');
  await other.close();
});

test('folders, tabs and settings are kept and told to every client', async () => {
  const other = await host.window();
  const folder = path.join(host.home, 'code');
  fs.mkdirSync(path.join(folder, 'inside'), { recursive: true });
  fs.mkdirSync(path.join(folder, '.hidden'));
  window.send('addFolder', { path: folder });
  assert.deepEqual((await other.next('folders', (body) => body._0.length === 1))._0, [slashes(folder)]);
  window.send('addFolder', { path: folder.toUpperCase() });
  window.send('addFolder', { path: path.join(folder, 'none') });
  assert.match((await window.next('error'))._0, /^not a folder: /);

  window.send('listDirectory', { path: slashes(folder) });
  assert.deepEqual((await window.next('directory'))._0, { path: slashes(folder), parent: slashes(host.home), folders: ['inside'], isHome: false });
  window.send('listDirectory', {});
  assert.equal((await window.next('directory'))._0.isHome, true);
  window.send('listDirectory', { path: 'C:/' });
  const drive = (await window.next('directory'))._0;
  assert.equal(drive.parent, 'This PC');
  assert.ok(drive.folders.includes('Windows'));
  window.send('listDirectory', { path: 'This PC' });
  const pc = (await window.next('directory'))._0;
  assert.ok(pc.folders.includes('C:') && pc.parent === undefined);
  window.send('listDirectory', { path: 'This PC/C:' });
  assert.equal((await window.next('directory'))._0.path, 'C:/');
  window.send('listDirectory', { path: 'C:/none at all' });
  assert.equal((await window.next('error'))._0, 'cannot open that folder');

  window.send('setTabLayout', { _0: { order: ['s:9:9'], pinned: ['s:9:9'] } });
  await other.next('tabLayout', (body) => body._0.pinned.length === 1);
  window.send('setKeepAwake', { _0: true });
  await other.next('keepAwake', (body) => body._0 === true);
  window.send('setKeepAwakeOptions', { _0: { display: false, onlyOnPower: false, onlyWhileWorking: false, minutes: 30 } });
  const options = (await other.next('keepAwakeOptions', (body) => body._0.minutes === 30))._0;
  assert.ok(Math.abs(options.until - Date.now() / 1000 - 1800) < 10);
  window.send('agents', { refresh: true });
  assert.deepEqual((await window.next('agents'))._0.map((agent) => agent.id), ['claude', 'codex', 'agy', 'copilot']);
  window.send('agentSetupStatus');
  assert.equal((await window.next('agentSetup'))._0.agents.length, 4);
  await other.close();
});

test('a client that never read a message larger than a frame gets it in pieces', async () => {
  const { info } = await cmdSession(window);
  const name = 'x'.repeat(300_000);
  // The layout is told back as it is: a message of 300 KB.
  const other = await host.window();
  window.sendFrame(2, 5, Buffer.from(JSON.stringify({ setTabLayout: { _0: { order: [name], pinned: [] } } })).subarray(0, 200_000));
  window.sendFrame(3, 5, Buffer.from(JSON.stringify({ setTabLayout: { _0: { order: [name], pinned: [] } } })).subarray(200_000));
  assert.equal((await other.next('tabLayout', (body) => body._0.order[0]?.length === 300_000))._0.order.length, 1);
  assert.equal(other.pieces, 2);
  window.send('setTabLayout', { _0: { order: [], pinned: [] } });
  window.send('kill', { session: info.id });
  await other.close();
});
