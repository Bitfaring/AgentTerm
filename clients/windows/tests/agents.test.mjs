import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { after, before, test } from 'node:test';
import { DatabaseSync } from 'node:sqlite';
import { fileURLToPath, pathToFileURL } from 'node:url';

import { Host, kSize, sleep } from './client.mjs';

const kTool = path.join(path.dirname(process.env.AGENTTERMD), 'agenttermd-cli.exe');
const kClaude = '.claude/settings.json';
const kUsers = { model: 'opus', hooks: { Stop: [{ hooks: [{ type: 'command', command: 'exit 0' }] }] } };

let host;
let window;
let relay;
const pushed = [];
let relayStatus = 200;

const inHome = (...parts) => path.join(host.home, ...parts);
const read = (...parts) => fs.readFileSync(inHome(...parts), 'utf8');
const report = (agent, matches) => window.next('agentSetup', ({ _0 }) => _0.busy.length === 0 && matches(_0.agents.find((one) => one.agent === agent)));
const stateOf = (client, id, matches) => client.next('sessions', ({ _0 }) => matches(_0.find((one) => one.id === id) ?? {})).then(({ _0 }) => _0.find((one) => one.id === id));

/** A session with the agent that stands in, ready for its lines. */
async function start(name, more = {}) {
  window.send('create', { _0: { size: { cols: 200, rows: 50 }, command: `${host.home}/bin/${name}.cmd`, cwd: host.home, ...more } });
  const { _0: info } = await window.next('attached');
  await window.shows(info.id, `${name} is here`);
  return info;
}
const tell = (id, event, input = {}) => window.type(id, `${event} ${JSON.stringify(input)}\r`);

before(async () => {
  relay = http.createServer((request, response) => {
    let body = '';
    request.on('data', (piece) => (body += piece));
    request.on('end', () => {
      const json = JSON.parse(body);
      if (request.url === '/v1/push') pushed.push(json);
      if (relayStatus === undefined) return;
      response.writeHead(request.url === '/v1/register' ? 200 : relayStatus, { 'content-type': 'application/json' });
      response.end(JSON.stringify(request.url === '/v1/register' ? { ticket: `for ${json.token}`, expires: 99 } : relayStatus === 200 ? { ok: true } : { reason: 'Unregistered' }));
    });
  });
  await new Promise((resolve) => relay.listen(0, '127.0.0.1', resolve));
  const folder = fs.mkdtempSync(path.join(process.env.TEMP, 'agentterm-agents-'));
  const bin = path.join(folder, 'home', 'bin');
  fs.mkdirSync(bin, { recursive: true });
  const agent = fileURLToPath(new URL('agent.mjs', import.meta.url));
  for (const name of ['claude', 'codex', 'copilot', 'agy']) fs.writeFileSync(path.join(bin, `${name}.cmd`), `@"${process.execPath}" "${agent}" ${name} %*\r\n`);
  const pathName = Object.keys(process.env).find((name) => name.toUpperCase() === 'PATH');
  host = await Host.start({
    folder,
    environment: { AGENTTERM_GRACE_SECONDS: '0.6', AGENTTERM_PUSH_RELAY: `http://127.0.0.1:${relay.address().port}`, [pathName]: `${bin};${process.env[pathName]}` },
  });
  for (const one of ['.claude', '.codex']) fs.mkdirSync(inHome(one), { recursive: true });
  fs.writeFileSync(inHome(kClaude), JSON.stringify({ ...kUsers, statusLine: { type: 'command', command: 'cat >/dev/null; echo mine' } }, null, 2) + '\n');
  window = await host.window();
});
after(async () => {
  relay.close();
  relay.closeAllConnections();
  await host.stop();
});

test('hooks go into the agents\' own configuration, and out of it again', async () => {
  const claude = read(kClaude);
  fs.writeFileSync(inHome('.codex/config.toml'), 'model = "x"\n');
  window.send('agentSetupStatus');
  await report('claude', (one) => one.installed && one.hooks === false && one.statusLine === false);
  window.send('runAgentSetup', { remove: false });
  await window.next('agentSetup', ({ _0 }) => _0.busy.length === 4);
  const { _0: done } = await report('claude', (one) => one.hooks === true && one.statusLine === true);
  const codex = done.agents.find((one) => one.agent === 'codex');
  assert.deepEqual([codex.hooks, codex.sharedServerOff, codex.problem], [true, true, undefined]);
  assert.ok(done.agents.every((one) => one.hooks && !one.problem), JSON.stringify(done.agents.map((one) => [one.agent, one.hooks, one.problem])));
  const [hooksFile] = fs.readdirSync(inHome('.copilot/hooks'));
  assert.match(hooksFile, /^agentterm(-dev)?\.json$/);
  fs.writeFileSync(inHome('.copilot/hooks/mine.json'), '{"version":1,"hooks":{}}');
  const settings = JSON.parse(read(kClaude));
  assert.equal(settings.model, 'opus');
  assert.equal(settings.hooks.Stop.length, 2);
  assert.match(settings.statusLine.command, /agenttermd-cli\.exe statusline$/);

  window.send('runAgentSetup', { remove: true });
  await report('claude', (one) => one.hooks === false && one.statusLine === false);
  assert.deepEqual(fs.readdirSync(inHome('.copilot/hooks')), ['mine.json']);
  assert.ok(!fs.existsSync(inHome('.gemini/config/hooks.json')));
  assert.equal(read(kClaude), claude);
  assert.equal(read('.codex/config.toml'), 'model = "x"\n');
  assert.ok(!fs.existsSync(inHome('.codex/daemon-off')), 'the shared server was not turned on again');

  // One Codex cannot read is left as it was.
  fs.writeFileSync(inHome('.codex/config.toml'), 'broken\n');
  window.send('runAgentSetup', { agent: 'codex', remove: false });
  const { _0: refused } = await report('codex', (one) => one.problem !== undefined);
  assert.match(refused.agents.find((one) => one.agent === 'codex').problem, /^Codex could not read its configuration with AgentTerm's hooks in it, so it was left as it was: Error: invalid configuration$/);
  assert.equal(read('.codex/config.toml'), 'broken\n');
  fs.writeFileSync(inHome('.codex/config.toml'), '');
  // And settings that are more than JSON.
  fs.writeFileSync(inHome(kClaude), '{ // mine\n}');
  window.send('runAgentSetup', { agent: 'claude', remove: false });
  await report('claude', (one) => /not plain JSON/.test(one.problem));
  assert.equal(read(kClaude), '{ // mine\n}');
  fs.writeFileSync(inHome(kClaude), claude);

  // The same by hand, in a terminal.
  const run = (...words) => spawnSync(kTool, words, { env: host.environment, encoding: 'utf8' });
  const all = run('setup');
  assert.equal(all.status, 0, all.stderr);
  for (const line of ['Claude Code: hooks yes, status line yes', 'Codex: hooks yes, shared server on', 'Copilot CLI: hooks yes', 'Antigravity: hooks yes']) assert.ok(all.stdout.includes(line), all.stdout);
  assert.match(all.stdout, /codex features disable/);
  assert.match(run('setup', 'status', 'codex').stdout, /^Codex: hooks yes, shared server on\s/);
  window.send('agentSetupStatus');
  await report('codex', (one) => one.hooks === true && one.sharedServerOff === false);
  assert.equal(run('setup', 'nothing').status, 2);
});

test('the status line saves the usage, and the user\'s own still shows', () => {
  const file = path.join(host.folder, 'usage.json');
  const input = JSON.stringify({ model: { display_name: 'X' }, cwd: host.home });
  const said = spawnSync(kTool, ['statusline'], { input, encoding: 'utf8', env: { ...host.environment, AGENTTERM_DEV_USAGE: file } });
  assert.equal(said.stdout.trim(), 'mine');
  assert.equal(fs.readFileSync(file, 'utf8'), input);
  fs.rmSync(file);
  // Outside a session it only shows theirs; a hook does nothing.
  assert.equal(spawnSync(kTool, ['statusline'], { input, encoding: 'utf8', env: host.environment }).stdout.trim(), 'mine');
  assert.ok(!fs.existsSync(file));
  assert.equal(spawnSync(kTool, ['hook', 'claude', 'Stop'], { input: '{}', env: host.environment }).status, 0);
});

test('a hook of an agent that serves many sessions is not taken for the one its environment names', () => {
  const codex = path.join(host.folder, 'codex.exe');
  fs.copyFileSync(process.env.ComSpec, codex);
  const heard = (words) => {
    const file = path.join(host.folder, `events-${words.length}.json`);
    const ran = spawnSync(codex, ['/d', '/c', ...words, kTool, 'hook', 'codex', 'Stop'], { input: '{}', encoding: 'utf8', windowsVerbatimArguments: true, env: { ...host.environment, AGENTTERM_DEV_EVENTS: file } });
    assert.equal(ran.status, 0, ran.stderr);
    return fs.existsSync(file);
  };
  assert.equal(heard(['echo', 'exec', '&']), true);
  assert.equal(heard(['echo', 'the', 'app-server', '&']), false);
});

test('a session shows what its agent does, and every device is told once', async () => {
  const { phone } = await host.pair(window);
  const info = await start('claude');
  assert.deepEqual([info.agent, info.link], ['claude', {}]);
  tell(info.id, 'SessionStart');
  await stateOf(window, info.id, (one) => one.link?.hooks === true);
  tell(info.id, 'UserPromptSubmit', { prompt: 'x' });
  const { state: working } = await stateOf(window, info.id, (one) => one.state?.working);
  assert.ok(Math.abs(working.working.since - Date.now() / 1000) < 5);
  tell(info.id, 'PostToolUse');
  await window.shows(info.id, 'PostToolUse: 1 ran');
  tell(info.id, 'Stop', { last_assistant_message: 'Đã xong a/b.' });
  const done = await stateOf(phone, info.id, (one) => one.state?.done);
  assert.deepEqual([done.state.done.said, done.unseen], ['Đã xong a/b.', true]);
  const { _0: notice } = await phone.next('notice');
  assert.deepEqual([notice.session, notice.kind.agent._0.done.said, notice.handled], [info.id, 'Đã xong a/b.', undefined]);
  for (const client of [phone, window]) assert.equal((await client.next('noticeAlert')).id, notice.id);
  // Opened on one, it goes from the other.
  phone.send('noticeSeen', { session: info.id, state: done.state });
  assert.equal((await window.next('noticeHandled', ({ id }) => id === notice.id)).handled.how, 'opened');
  await stateOf(window, info.id, (one) => one.state?.done && one.unseen === undefined);

  // Its next instruction, given from away; one to what it said before is not typed.
  phone.send('answer', { session: info.id, to: done.state, text: 'go on' });
  await window.shows(info.id, 'typed <go on>');
  phone.send('answer', { session: info.id, to: { done: { said: 'else' } }, text: 'never' });
  assert.match((await phone.next('error'))._0, /moved on/);

  // Leave to run a command is given only while its terminal shows that command.
  const asks = { tool_name: 'Bash', tool_input: { command: 'npm test' } };
  tell(info.id, 'PermissionRequest', asks);
  const { state: asked } = await stateOf(phone, info.id, (one) => one.state?.waitingForPermission);
  assert.deepEqual(asked.waitingForPermission._0, { text: 'npm test', choices: ['Allow', 'Deny'] });
  phone.send('answer', { session: info.id, to: asked, text: 'Allow' });
  assert.match((await phone.next('error'))._0, /does not show that question/);
  const edge = '╌'.repeat(20);
  const question = `${edge}\n npm test\n${edge}\n\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n\n esc to cancel`;
  window.type(info.id, `show ${Buffer.from(question).toString('base64')}\r`);
  await window.shows(info.id, ' esc to cancel');
  phone.send('answer', { session: info.id, to: asked, text: 'Allow' });
  await window.shows(info.id, 'typed <>');
  window.send('kill', { session: info.id });
  await window.next('exited', ({ session }) => session === info.id);
  phone.close();
});

test('an agent is done once what it left in the background is', async () => {
  const info = await start('claude');
  const server = { id: 'b1', type: 'shell', status: 'running' };
  const subagents = ['a1', 'a2'].map((id) => ({ id, type: 'subagent', status: 'running' }));
  const steps = [
    ['UserPromptSubmit', { prompt: 'go' }],
    ['Stop', { last_assistant_message: 'started', background_tasks: [server, ...subagents] }],
    ['PermissionRequest', { agent_id: 'a1', tool_name: 'Bash', tool_input: { command: 'npm test' } }],
    ['PostToolUse', { agent_id: 'a2', tool_name: 'Bash' }],
    ['PostToolUse', { agent_id: 'a1', tool_name: 'Bash' }],
    ['UserPromptSubmit', { prompt: '<task-notification>' }],
    ['Stop', { last_assistant_message: 'noted', background_tasks: [server] }],
    ['UserPromptSubmit', { prompt: '<task-notification>' }],
    ['Stop', { last_assistant_message: 'All of it.', background_tasks: [] }],
  ];
  for (const [event, input] of steps) {
    tell(info.id, event, input);
    // A hook's event takes the place of the one before: longer than the host takes to read it.
    await sleep(400);
  }
  const seen = [];
  while (!seen.at(-1)?.done) seen.push((await stateOf(window, info.id, (one) => one.state)).state);
  assert.deepEqual(seen.map((state) => Object.keys(state)[0]).filter((name, at, all) => name !== all[at - 1]), ['working', 'waitingForPermission', 'working', 'done']);
  assert.equal(seen.at(-1).done.said, 'All of it.');
  const { _0: notice } = await window.next('notice', ({ _0 }) => _0.session === info.id && _0.kind.agent?._0.done);
  assert.equal(notice.kind.agent._0.done.said, 'All of it.');
  window.send('kill', { session: info.id });
  await window.next('exited', ({ session }) => session === info.id);
});

test('an agent typed in a shell is found, and one without hooks is said to have none', async () => {
  window.send('create', { _0: { size: kSize, command: 'cmd.exe', cwd: host.home } });
  const { _0: shell } = await window.next('attached');
  assert.equal(shell.link, undefined);
  window.type(shell.id, `${host.home}\\bin\\codex.cmd\r`);
  await window.shows(shell.id, 'codex is here');
  tell(shell.id, 'UserPromptSubmit');
  const found = await stateOf(window, shell.id, (one) => one.typedAgent && one.state?.working);
  assert.deepEqual([found.typedAgent, found.link], ['codex', { hooks: true }]);
  tell(shell.id, 'Interrupt');
  // Told by who stopped it: nothing to be seen.
  const interrupted = await stateOf(window, shell.id, (one) => one.typedAgent && one.state?.done);
  assert.deepEqual([interrupted.state.done, interrupted.unseen], [{ stopped: 'interrupted' }, undefined]);

  const codex = await start('codex');
  assert.match(codex.stateNote, /Trust all and continue/);
  window.type(codex.id, 'hello\r');
  await stateOf(window, codex.id, (one) => one.link?.hooks === false);
  for (const { id } of [shell, codex]) window.send('kill', { session: id });
  await window.next('exited', ({ session }) => session === codex.id);
});

test('a phone that is away is told through the relay, which cannot read it', async () => {
  const { phone, token, device } = await host.pair(window, { name: 'Away iPhone' });
  const key = crypto.randomBytes(32);
  phone.send('pushRegister', { _0: { token: 'ABCD', key: key.toString('base64'), mac: 'my-pc' } });
  await phone.next('pushState', ({ _0 }) => _0.on);
  phone.send('liveActivity', { startToken: 'EF01' });
  phone.send('deviceInBackground', { _0: true });
  const info = await start('claude');
  const until = async (matches) => {
    for (let attempt = 0; attempt < 100; attempt += 1) {
      const found = pushed.find(matches);
      if (found) return found;
      await sleep(50);
    }
    throw new Error(`not pushed; there was ${JSON.stringify(pushed)}`);
  };
  tell(info.id, 'Notification', { notification_type: 'elicitation_dialog', message: 'Tên của bạn?' });
  const push = await until((one) => one.payload);
  assert.deepEqual([push.token, push.ticket, push.expires], ['abcd', 'for abcd', 99]);
  assert.ok(!JSON.stringify(push).includes('Tên'), 'the relay can read it');
  const sealed = Buffer.from(push.payload, 'base64');
  const open = crypto.createDecipheriv('aes-256-gcm', key, sealed.subarray(0, 12), { authTagLength: 16 });
  open.setAAD(Buffer.from(push.collapse));
  open.setAuthTag(sealed.subarray(-16));
  const notice = JSON.parse(Buffer.concat([open.update(sealed.subarray(12, -16)), open.final()]).toString('utf8'));
  assert.equal(push.collapse, `my-pc-${notice.id}`);
  assert.deepEqual(notice.state, { waitingForAnswer: { _0: { text: 'Tên của bạn?', choices: [] } } });
  const { activity } = await until((one) => one.activity);
  assert.deepEqual([activity.token, activity.event, activity.state.asking, activity.state.waiting.length], ['ef01', 'start', 1, 1]);
  assert.ok(!phone.heard.some(({ name }) => name === 'noticeAlert'), 'it was told twice');

  // Dismissed at the PC, it is taken back.
  window.send('handleNotice', { id: notice.id, how: 'dismissed' });
  assert.equal((await until((one) => one.gone)).gone, push.collapse);

  // One Apple no longer knows is said, and told no more.
  relayStatus = 410;
  tell(info.id, 'Stop', { last_assistant_message: 'ok' });
  const { _0: failures } = await window.next('failures', ({ _0 }) => _0.some((one) => one.part === 'push'));
  assert.match(failures.at(-1).reason, /The relay said: Unregistered \(HTTP 410\)\. It is no longer told/);
  phone.close();
  const back = await host.reach(token, { name: 'Away iPhone' });
  await back.next('pushState', ({ _0 }) => _0.off);
  assert.ok(!fs.readFileSync(path.join(host.state, 'push.json'), 'utf8').includes(key.toString('base64')));
  assert.ok(!host.log().includes('Tên') && !host.log().includes(device));
  window.send('kill', { session: info.id });
  await window.next('exited', ({ session }) => session === info.id);
  back.close();
});

test('a session is named after its conversation, with what it has used', async () => {
  const info = await start('claude', { command: `${host.home}/bin/claude.cmd --resume known-1` });
  assert.equal(info.conversationID, 'known-1');
  const folder = inHome('.claude/projects', path.resolve(host.home).replace(/[^A-Za-z0-9]/g, '-'));
  fs.mkdirSync(folder, { recursive: true });
  const line = (json) => `${JSON.stringify(json)}\n`;
  fs.writeFileSync(path.join(folder, 'known-1.jsonl'), line({ type: 'user', message: { content: 'Fix  the\nlogin' } }) + line({ message: { model: 'm-1', usage: { input_tokens: 7, cache_read_input_tokens: 93 } } }));
  const named = await stateOf(window, info.id, (one) => one.summary && one.usage);
  assert.deepEqual([named.summary, named.usage.model, named.usage.contextTokens], ['Fix the login', 'm-1', 100]);
  window.send('kill', { session: info.id });
  await window.next('exited', ({ session }) => session === info.id);
});

test('Copilot CLI says what it does, and its session is named', async () => {
  const info = await start('copilot');
  tell(info.id, 'permissionRequest', { toolName: 'powershell', toolInput: { command: 'npm test' } });
  const { state } = await stateOf(window, info.id, (one) => one.state?.waitingForPermission);
  assert.deepEqual(state.waitingForPermission._0, { text: 'npm test', choices: [] });
  // Its questions come in the order its form was written, not in that of their names.
  const properties = { size: { title: 'Which size?', enum: ['S', 'L'] }, color: { title: 'Which color?', enum: ['Red'] } };
  tell(info.id, 'preToolUse', { toolName: 'ask_user', toolArgs: { message: 'm', requestedSchema: { properties } } });
  const { state: asking } = await stateOf(window, info.id, (one) => one.state?.waitingForAnswer);
  assert.deepEqual(asking.waitingForAnswer._0, { text: 'Which size?', choices: ['S', 'L'], number: 1, of: 2 });
  tell(info.id, 'agentStop');
  await stateOf(window, info.id, (one) => one.state?.done);
  const folder = inHome('.copilot/session-state/c-1');
  fs.mkdirSync(folder, { recursive: true });
  fs.writeFileSync(path.join(folder, 'events.jsonl'), `${JSON.stringify({ type: 'session.usage_record', data: { usage: { modelDisplayName: 'Small 1', inputTokens: 12, maxPromptTokens: 99 } } })}\n`);
  fs.writeFileSync(path.join(folder, 'workspace.yaml'), `id: c-1\ncwd: ${path.resolve(host.home)}\nname: "Fix: the menu"\n`);
  const named = await stateOf(window, info.id, (one) => one.summary && one.usage);
  assert.deepEqual([named.summary, named.conversationID, named.usage.model, named.usage.contextTokens, named.usage.contextWindow], ['Fix: the menu', 'c-1', 'Small 1', 12, 99]);
  window.send('kill', { session: info.id });
  await window.next('exited', ({ session }) => session === info.id);
});

test('Antigravity says what it does, and its session is named before its list has it', async () => {
  const info = await start('agy');
  assert.match(info.stateNote, /does not say when it waits/);
  const input = { conversationId: 'a-1' };
  const logs = inHome('.gemini/antigravity-cli/brain/a-1/.system_generated/logs');
  fs.mkdirSync(logs, { recursive: true });
  const lines = [{ type: 'USER_INPUT', content: '<USER_REQUEST>\nFix the menu\n</USER_REQUEST>\n<MORE>x</MORE>' }, { type: 'PLANNER_RESPONSE', model: 'gemini-x-low', input_tokens: 5, cache_read_tokens: 10 }];
  fs.writeFileSync(path.join(logs, 'transcript_full.jsonl'), lines.map((line) => `${JSON.stringify(line)}\n`).join(''));
  fs.writeFileSync(inHome('.gemini/antigravity-cli/settings.json'), '{"model":"Gemini X"}');
  tell(info.id, 'PreInvocation', input);
  await stateOf(window, info.id, (one) => one.state?.working);
  tell(info.id, 'PreToolUse', { ...input, toolCall: { name: 'run_command' } });
  await stateOf(window, info.id, (one) => one.link?.hooks && one.state === undefined);
  tell(info.id, 'Stop', { ...input, fullyIdle: true });
  await stateOf(window, info.id, (one) => one.state?.done);
  const named = await stateOf(window, info.id, (one) => one.summary && one.usage);
  assert.deepEqual([named.summary, named.usage.contextTokens, named.usage.effort, named.usage.model], ['Fix the menu', 15, 'low', 'Gemini X']);
  const store = new DatabaseSync(inHome('.gemini/antigravity-cli/conversation_summaries.db'));
  store.exec('CREATE TABLE conversation_summaries (conversation_id text PRIMARY KEY, title text NOT NULL, preview text NOT NULL, workspace_uris text NOT NULL)');
  store.prepare('INSERT INTO conversation_summaries VALUES (?, ?, ?, ?)').run('a-1', 'Menu của tôi', 'x', JSON.stringify([pathToFileURL(host.home).href]));
  store.close();
  await stateOf(window, info.id, (one) => one.summary === 'Menu của tôi');
  window.send('kill', { session: info.id });
  await window.next('exited', ({ session }) => session === info.id);
});

test('a relay that does not answer does not hold a host that is to stop', async () => {
  const { phone } = await host.pair(window, { name: 'Last iPhone' });
  phone.send('pushRegister', { _0: { token: '9999', key: crypto.randomBytes(32).toString('base64'), mac: 'my-pc' } });
  await phone.next('pushState', ({ _0 }) => _0.on);
  relayStatus = undefined;
  phone.send('deviceInBackground', { _0: true });
  const info = await start('claude');
  const before = pushed.length;
  tell(info.id, 'Stop', { last_assistant_message: 'ok' });
  for (let attempt = 0; attempt < 100 && pushed.length === before; attempt += 1) await sleep(50);
  assert.ok(pushed.length > before, 'not pushed');
  const at = Date.now();
  spawnSync('powershell', ['-NoProfile', '-Command', `[Threading.EventWaitHandle]::OpenExisting('Local\\AgentTermHostStop-${host.port}').Set()`]);
  assert.equal(await host.ended, 0);
  assert.ok(Date.now() - at < 8000, `it took ${Date.now() - at} ms`);
});
