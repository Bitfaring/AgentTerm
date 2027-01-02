// What an agent is at while it works, and why its turn ended early, as devices are told of it. The cases of
// clients/Tests/AgentTermHostTests/Agents/AgentWorkTests.swift that need a session.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { after, before, test } from 'node:test';
import { fileURLToPath } from 'node:url';

import { Host, sleep } from './client.mjs';

const kTool = path.join(path.dirname(process.env.AGENTTERMD), 'agenttermd-cli.exe');
const kWorker = fileURLToPath(new URL('worker.mjs', import.meta.url));

let host;
let window;
let phone;

before(async () => {
  host = await Host.start({ environment: { AGENTTERM_GRACE_SECONDS: '0.3' } });
  window = await host.window();
  ({ phone } = await host.pair(window));
  fs.writeFileSync(path.join(host.home, 'claude.cmd'), `@"${process.execPath}" "${kWorker}" "${kTool}"\r\n`);
});
after(() => host.stop());

/** A session with the agent that stands in, and every state and activity the phone is told of it, in order. */
async function atWork() {
  // Wide: what is typed is echoed, and a folded line is read whole all the same.
  window.send('create', { _0: { size: { cols: 400, rows: 30 }, command: `${host.home}/claude.cmd`, cwd: host.home } });
  const { _0: info } = await window.next('attached');
  await window.shows(info.id, 'at work');
  const of = ({ _0 }) => _0.find((one) => one.id === info.id);
  const until = async (matches) => of(await phone.next('sessions', (body) => of(body) && matches(of(body))));
  let count = 0;
  return {
    id: info.id,
    /** Says events that run at once, and waits until each was. */
    async say(...events) {
      // What was told before is not what these bring.
      phone.forget('sessions');
      window.type(info.id, `${JSON.stringify(events)}\r`);
      count += 1;
      await window.shows(info.id, `said ${count}: heard`);
    },
    until,
    /** Shown on the phone, which names its state as an app from before 2.0 knows it. */
    async see(said) {
      phone.forget('sessions');
      phone.send('noticeSeen', { session: info.id, state: { done: { said } } });
      await until(({ unseen }) => unseen === undefined);
    },
    end() {
      window.send('kill', { session: info.id });
      return window.next('exited', ({ session }) => session === info.id);
    },
  };
}

const subagent = (number) => ({ agent_id: `a${number}`, agent_type: 'Explore' });
const events = () => fs.readdirSync(path.join(host.state, 'usage', 'events'));

test('hooks that run at once are all heard, and none leaves a file', async () => {
  const { id, say, until, see, end } = await atWork();
  await say(['UserPromptSubmit', {}]);
  assert.equal((await until(({ state }) => state?.working)).activity, undefined);
  await say(...Array.from({ length: 8 }, (_, at) => ['SubagentStart', subagent(at)]));
  await until(({ activity }) => activity?.subagents === 8);
  await say(...Array.from({ length: 6 }, (_, at) => ['SubagentStop', subagent(at)]));
  await say(['PreToolUse', { tool_name: 'Bash', tool_input: { command: 'secret' } }]);
  const told = await until(({ activity }) => activity?.kind === 'command' && activity.subagents === 2);
  assert.ok(told.state.working);
  assert.ok(!JSON.stringify(told).includes('secret'), 'the command is told');

  // The user's own doing is not told them, nor to be seen; the limit is, once.
  await say(['Interrupt', { source: 'user' }]);
  const interrupted = await until(({ state }) => state?.done);
  assert.deepEqual([interrupted.state.done, interrupted.activity, interrupted.unseen], [{ stopped: 'interrupted' }, undefined, undefined]);
  await say(['UserPromptSubmit', {}]);
  await until(({ state }) => state?.working);
  await say(['StopFailure', { error: 'rate_limit', last_assistant_message: 'You have reached your limit.' }]);
  const limit = { said: 'You have reached your limit.', stopped: 'limit' };
  const stopped = await until(({ state }) => state?.done);
  assert.deepEqual([stopped.state.done, stopped.unseen], [limit, true]);
  const { _0: notice } = await phone.next('notice');
  assert.deepEqual([notice.session, notice.kind.agent._0.done], [id, limit]);
  assert.equal((await phone.next('noticeAlert')).id, notice.id);
  assert.ok(!phone.heard.some(({ name }) => name === 'notice'), 'the interrupt is told of');

  await see(limit.said);
  assert.deepEqual((await window.next('noticeSeen')).state, { done: limit });
  assert.deepEqual(events(), []);
  await end();
});

test('an agent asked to compact is done still, and is stopped with Escape', async () => {
  const { id, say, until, see, end } = await atWork();
  await say(['UserPromptSubmit', {}]);
  await say(['Stop', { last_assistant_message: 'Hi.' }]);
  await until(({ state }) => state?.done);
  await see('Hi.');
  const isCompacting = ({ activity }) => activity?.kind === 'compacting';
  await say(['PreCompact', { trigger: 'manual' }]);
  const told = await until(isCompacting);
  assert.deepEqual([told.state.done.said, told.unseen], ['Hi.', undefined]);
  await say(['PostCompact', { trigger: 'manual' }]);
  await until((one) => one.state?.done && !one.activity);
  await say(['PreCompact', { trigger: 'manual' }]);
  await until(isCompacting);
  phone.forget('sessions');
  window.type(id, '\x1b');
  assert.equal((await until((one) => !one.activity)).state.done.said, 'Hi.');
  await end();
});

test('what an agent was at is not told of a session that ended meanwhile', async () => {
  const { id, say, until, end } = await atWork();
  await say(['UserPromptSubmit', {}]);
  await until(({ state }) => state?.working);
  // Told a moment later, once for what follows: it ends before that.
  await say(['PreToolUse', { tool_name: 'Read' }]);
  await end();
  phone.forget('sessions');
  await sleep(700);
  assert.ok(!phone.heard.some(({ name, body }) => name === 'sessions' && body._0.some((one) => one.id === id)));
  // The host goes on.
  const next = await atWork();
  await next.say(['UserPromptSubmit', {}], ['SubagentStart', subagent(1)]);
  await next.until(({ state, activity }) => state?.working && activity?.subagents === 1);
  await next.end();
  assert.deepEqual(events(), []);
});
