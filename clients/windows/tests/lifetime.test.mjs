import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { after, before, test } from 'node:test';

import { Host, cmdSession, kSize, sleep } from './client.mjs';

let host;

before(async () => {
  host = await Host.start();
});
after(() => host.stop());

test('a session outlives the window, and a second host leaves the first alone', async () => {
  const window = await host.window();
  const { info } = await cmdSession(window);
  window.type(info.id, 'set KEPT=still here\r');
  await window.close();
  const second = spawn(process.env.AGENTTERMD, [], { env: host.environment, stdio: 'ignore' });
  assert.equal(await new Promise((resolve) => second.on('exit', resolve)), 2);
  const again = await host.window();
  assert.equal((await again.next('sessions'))._0[0].id, info.id);
  again.send('attach', { session: info.id, size: kSize });
  await again.next('replayed');
  again.type(info.id, 'echo %KEPT%\r');
  await again.shows(info.id, 'still here\r\n');
  await again.close();
});

test('a host that was killed is reported by the next, once', async () => {
  const window = await host.window();
  window.send('addFolder', { path: host.home });
  await window.next('folders', (body) => body._0.length === 1);
  fs.writeFileSync(path.join(host.state, 'tabs.json'), '{ broken');
  await host.kill();
  await host.run();
  const after = await host.window();
  const failures = (await after.next('failures'))._0;
  const died = failures.find((failure) => failure.part === 'host');
  assert.equal(died.restarted, true);
  assert.equal(died.ended[0].name, 'Command Prompt');
  assert.equal(failures.find((failure) => failure.part === 'savedState').name, 'tabs');
  assert.equal((await after.next('folders'))._0.length, 1);
  after.send('dismissFailure', { id: died.id });
  await after.next('failures', (body) => !body._0.some((failure) => failure.id === died.id));
  await after.close();
});

test('a host that is asked to stop leaves nothing to report, and ends its sessions', async () => {
  const window = await host.window();
  const { info } = await cmdSession(window);
  window.type(info.id, 'ping -n 60 127.0.0.78\r');
  await window.shows(info.id, 'Pinging');
  const name = `Local\\AgentTermHostStop-${host.port}`;
  spawnSync('powershell', ['-NoProfile', '-Command', `[Threading.EventWaitHandle]::OpenExisting('${name}').Set()`]);
  assert.equal(await host.ended, 0);
  assert.equal(fs.existsSync(path.join(host.state, `host-${host.port}.json`)), false);
  assert.match(host.log(), /stopped, as asked/);
  const left = spawnSync('powershell', ['-NoProfile', '-Command', "@(Get-CimInstance Win32_Process -Filter \"Name='PING.EXE'\" | Where-Object CommandLine -like '*127.0.0.78*').Count"]);
  assert.equal(left.stdout.toString().trim(), '0');
  await host.run();
});

test('a client that does not read does not fill the host, and catches up', async () => {
  const window = await host.window();
  const { info } = await cmdSession(window);
  const slow = await host.window();
  // Looking for a text in all of it would be what the test waits for.
  slow.keeps = window.keeps = 64 * 1024;
  slow.send('attach', { session: info.id, size: kSize });
  await slow.next('replayed');
  const file = path.join(host.home, 'long.txt');
  fs.writeFileSync(file, Array.from({ length: 200_000 }, (_, index) => `row ${index} ${'.'.repeat(60)}`).join('\r\n'));
  const memory = () => Number(spawnSync('powershell', ['-NoProfile', '-Command', `(Get-Process -Id ${host.process.pid}).PrivateMemorySize64`]).stdout.toString()) / 1024 / 1024;
  const before = memory();
  window.type(info.id, 'type long.txt & echo all-of-it\r');
  // Reading stops while this blocks the whole test.
  const until = Date.now() + 4000;
  while (Date.now() < until);
  const most = memory();
  assert.ok(most - before < 250, `it grew from ${before.toFixed(0)} to ${most.toFixed(0)} MB`);
  await slow.shows(info.id, 'all-of-it', 40_000);
  await window.shows(info.id, 'all-of-it', 40_000);
  await sleep(100);
});

test('a host that was killed with no window open is started again, but not for ever', async () => {
  const own = await Host.start({ environment: { AGENTTERM_KEEP_RUNNING: '1' } });
  const marker = path.join(own.state, `host-${own.port}.json`);
  const next = async (before) => {
    for (let tries = 0; tries < 200; ++tries) {
      try {
        const { pid } = JSON.parse(fs.readFileSync(marker, 'utf8'));
        if (pid !== before) return pid;
      } catch {}
      await sleep(50);
    }
    throw new Error(`no host after ${before}: ${own.log()}`);
  };
  // Its marker, not its port: the port answers a moment before anything follows the host, and one
  // killed in that moment is not started again.
  let pid = await next();
  const stop = () => spawnSync('powershell', ['-NoProfile', '-Command', `[Threading.EventWaitHandle]::OpenExisting('Local\\AgentTermHostStop-${own.port}').Set()`]);
  try {
    process.kill(pid);
    pid = await next(pid);
    let window = await own.window();
    let failures = (await window.next('failures'))._0;
    assert.equal(failures.length, 1);
    assert.equal(failures[0].restarted, true);
    await window.close();
    process.kill(pid);
    pid = await next(pid);
    process.kill(pid);
    for (let tries = 0; tries < 200 && !/one after another/.test(own.log()); ++tries) await sleep(50);
    assert.match(own.log(), /not started, as the hosts before this one died one after another/);
    assert.equal(fs.existsSync(marker), false);
    // The user starts it.
    await own.run();
    window = await own.window();
    failures = (await window.next('failures'))._0;
    assert.deepEqual(failures.map((one) => one.broken), [false, false, true]);
    await window.close();
    // One that is asked to stop stays so.
    pid = own.process.pid;
    stop();
    assert.equal(await own.ended, 0);
    await sleep(2600);
    assert.equal(fs.existsSync(marker), false);
  } finally {
    stop();
    await own.stop();
  }
});
