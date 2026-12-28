import assert from 'node:assert/strict';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { after, before, test } from 'node:test';
import { fileURLToPath } from 'node:url';

import { Host, kSize, sleep } from './client.mjs';

// The agents' services are a stand-in on this PC, and so are the sign-ins: no account is asked for.
let host;
let window;
let service;
let answer;
const asked = [];

const of = (list, agent) => list.find((one) => one.agent === agent);

before(async () => {
  service = http.createServer((request, response) => {
    asked.push({ url: request.url, method: request.method, headers: request.rawHeaders.reduce((all, word, at, words) => (at % 2 ? all : [...all, [word.toLowerCase(), words[at + 1]]]), []) });
    answer(request, response);
  });
  await new Promise((resolve) => service.listen(0, '127.0.0.1', resolve));
  const folder = fs.mkdtempSync(path.join(process.env.TEMP, 'agentterm-usage-'));
  const bin = path.join(folder, 'home', 'bin');
  fs.mkdirSync(bin, { recursive: true });
  const agent = fileURLToPath(new URL('agent.mjs', import.meta.url));
  for (const name of ['claude', 'codex']) fs.writeFileSync(path.join(bin, `${name}.cmd`), `@"${process.execPath}" "${agent}" ${name} %*\r\n`);
  fs.mkdirSync(path.join(folder, 'home', '.claude'), { recursive: true });
  fs.writeFileSync(path.join(folder, 'home', '.claude', '.credentials.json'), JSON.stringify({ claudeAiOauth: { accessToken: 'stand-in', refreshToken: 'never-used', expiresAt: Date.now() + 3600_000, subscriptionType: 'max', rateLimitTier: 'default_claude_max_5x' } }));
  host = await Host.start({ folder, environment: { AGENTTERM_ACCOUNT_SERVICE: `http://127.0.0.1:${service.address().port}` } });
  window = await host.window();
});
after(async () => {
  service.closeAllConnections();
  service.close();
  await host.stop();
});

const start = async (name) => {
  window.send('create', { _0: { size: kSize, command: `${host.home}/bin/${name}.cmd`, cwd: host.home } });
  return (await window.next('attached'))._0;
};

test('what an account has used is asked for while its agent has a session, and told to every app', async () => {
  answer = (request, response) => {
    response.setHeader('set-cookie', 'who=me');
    response.end(JSON.stringify({ limits: [{ kind: 'session', percent: 58, resets_at: '2027-01-01T00:00:00Z' }, { kind: 'weekly_all', percent: 30 }] }));
  };
  window.send('accountUsage', { refresh: true });
  assert.deepEqual((await window.next('accountUsage'))._0, []);
  assert.equal(asked.length, 0, 'asked with no agent running');

  await start('claude');
  const usage = of((await window.next('accountUsage', ({ _0 }) => _0.length > 0))._0, 'claude');
  assert.deepEqual([usage.plan, usage.showsRemaining, usage.problem], ['Max 5x', false, undefined]);
  assert.deepEqual(usage.groups[0].limits.map((one) => [one.title, one.usedPercent]), [['Current session', 58], ['Current week (all models)', 30]]);
  assert.deepEqual(asked.map((one) => [one.method, one.url]), [['GET', '/api.anthropic.com/api/oauth/usage?cedar_ember=1']]);
  const headers = asked[0].headers;
  assert.deepEqual(headers.filter(([name]) => name === 'authorization'), [['authorization', 'Bearer stand-in']]);
  assert.deepEqual(headers.filter(([name]) => name === 'user-agent'), [['user-agent', 'claude-code/2.1.0']]);

  // Not again in a tight loop; one that comes is told at once.
  window.send('accountUsage', { refresh: true });
  await window.next('accountUsage');
  const late = await host.window();
  assert.equal(of((await late.next('accountUsage'))._0, 'claude').plan, 'Max 5x');
  await late.close();
  await sleep(200);
  assert.equal(asked.length, 1);
});

test('a sign-in is not sent on to where the service points, and never shown', async () => {
  let isFollowed = false;
  answer = (request, response) => {
    if (request.url.startsWith('/elsewhere')) isFollowed = true;
    response.writeHead(302, { location: '/elsewhere' });
    response.end();
  };
  fs.mkdirSync(path.join(host.home, '.codex'), { recursive: true });
  fs.writeFileSync(path.join(host.home, '.codex', 'auth.json'), JSON.stringify({ tokens: { access_token: 'stand-in-codex' } }));
  await start('codex');
  const usage = of((await window.next('accountUsage', ({ _0 }) => of(_0, 'codex')))._0, 'codex');
  assert.equal(usage.problem, 'ChatGPT answered with an error (302).');
  assert.ok(!isFollowed);
  assert.ok(!JSON.stringify(window.heard).includes('stand-in-codex'));
  assert.ok(!host.log().includes('stand-in'), 'in the log');
  // Nothing of what was answered before is given back: no cookie.
  assert.ok(asked.every((one) => one.headers.every(([name]) => name !== 'cookie')));
});

test('a service that does not answer holds up neither the sessions nor a stop', async () => {
  const quiet = await Host.start({ folder: undefined, environment: { AGENTTERM_ACCOUNT_SERVICE: `http://127.0.0.1:${service.address().port}` } });
  const client = await quiet.window();
  answer = () => {};
  const bin = path.join(quiet.home, 'bin');
  fs.mkdirSync(bin, { recursive: true });
  fs.mkdirSync(path.join(quiet.home, '.claude'), { recursive: true });
  fs.writeFileSync(path.join(quiet.home, '.claude', '.credentials.json'), JSON.stringify({ claudeAiOauth: { accessToken: 'stand-in', expiresAt: Date.now() + 3600_000 } }));
  fs.writeFileSync(path.join(bin, 'claude.cmd'), '@echo here\r\n@pause\r\n');
  const before = asked.length;
  client.send('create', { _0: { size: kSize, command: `${quiet.home}/bin/claude.cmd`, cwd: quiet.home } });
  const { _0: info } = await client.next('attached');
  await client.shows(info.id, 'here');
  for (let tries = 0; tries < 100 && asked.length === before; tries += 1) await sleep(50);
  assert.equal(asked.length, before + 1);
  const at = Date.now();
  await quiet.stop();
  assert.ok(Date.now() - at < 5000, `it took ${Date.now() - at} ms`);
});
