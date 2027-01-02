// The questions an agent asks in one call: all of them are told, one after another, and answered from a
// device. The cases of clients/Tests/AgentTermHostTests/Agents/SeveralQuestionsTests.swift.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { after, before, test } from 'node:test';
import { fileURLToPath } from 'node:url';

import { Host, sleep } from './client.mjs';

const kTool = path.join(path.dirname(process.env.AGENTTERMD), 'agenttermd-cli.exe');
const kForm = fileURLToPath(new URL('form.mjs', import.meta.url));

let host;
let window;
let phone;

before(async () => {
  host = await Host.start();
  window = await host.window();
  ({ phone } = await host.pair(window));
});
after(() => host.stop());

/** A session that asks three questions: with what waits for one of them, and what it was answered. The
 *  agent is the session's command, or typed by hand in a shell. */
async function asking(name, cols, { isTyped = false } = {}) {
  const folder = path.join(host.home, name);
  const file = path.join(folder, 'answers.json');
  fs.mkdirSync(folder, { recursive: true });
  fs.writeFileSync(path.join(folder, 'claude.cmd'), `@"${process.execPath}" "${kForm}" "${kTool}" "${file}"\r\n`);
  window.send('create', { _0: { size: { cols, rows: 30 }, command: isTyped ? 'cmd.exe' : `${host.home}/${name}/claude.cmd`, cwd: host.home } });
  const { _0: info } = await window.next('attached');
  if (isTyped) window.type(info.id, `${path.join(folder, 'claude.cmd')}\r`);
  const state = async (matches) => {
    const isIt = (one) => one.id === info.id && one.state && matches(one.state);
    const { _0: sessions } = await phone.next('sessions', ({ _0 }) => _0.some(isIt), 15_000);
    return sessions.find(isIt).state;
  };
  const asked = (number) => state(({ waitingForAnswer }) => waitingForAnswer?._0.number === number);
  const answers = async (patience = 10_000) => {
    for (const until = Date.now() + patience; Date.now() < until; await sleep(50)) if (fs.existsSync(file)) return JSON.parse(fs.readFileSync(file, 'utf8'));
    return undefined;
  };
  const end = async () => {
    window.send('kill', { session: info.id });
    await window.next('exited', ({ session }) => session === info.id);
  };
  return { id: info.id, state, asked, answers, end };
}

for (const cols of [80, 44])
  test(`every question of a call is answered from a device, ${cols} columns wide`, async () => {
    const { id, state, asked, answers, end } = await asking(`form-${cols}`, cols);
    const first = await asked(1);
    assert.deepEqual(first.waitingForAnswer._0, { text: 'Which color?', choices: ['Red', 'Green', 'Blue'], number: 1, of: 3, details: Array(3).fill('Says more of it') });
    phone.send('answer', { session: id, to: first, text: 'Green' });
    const second = await asked(2);
    assert.equal(second.waitingForAnswer._0.several, true);
    phone.send('answer', { session: id, to: second, text: 'Basil', picked: ['Ham', 'Olive'] });
    phone.send('answer', { session: id, to: await asked(3), text: 'Huge' });
    // The last submits them all, without a key typed in the terminal.
    assert.deepEqual(await answers(), [['Green'], ['Ham', 'Olive', 'Basil'], ['Huge']]);
    assert.equal((await state(({ done }) => done)).done.said, 'All answered.');
    assert.ok(!phone.heard.some(({ name }) => name === 'error'), 'an answer was refused');
    await end();
  });

test('a question answered in the terminal is gone on from, and an answer to it refused', async () => {
  const { id, asked, answers, end } = await asking('form-terminal', 80);
  const first = await asked(1);
  const type = (keys) => {
    // What was told before is not what the keys bring.
    phone.forget('sessions');
    window.type(id, keys);
  };
  type('\r');
  await asked(2);
  phone.send('answer', { session: id, to: first, text: 'Blue' });
  assert.match((await phone.next('error'))._0, /moved on/);
  // Back, and on again: the device follows.
  type('\x1b[D');
  await asked(1);
  type('\t');
  await asked(2);
  type('\r\x1b[C');
  const last = await asked(3);
  type('\r');
  assert.equal(await answers(1500), undefined, 'what is answered in the terminal is submitted there');
  phone.send('answer', { session: id, to: last, text: 'Small' });
  assert.match((await phone.next('error'))._0, /does not show that question/);
  type('\r');
  assert.deepEqual(await answers(), [['Red'], ['Ham'], ['Small']]);
  await end();
});

test('an app from before 2.0 answers the question as it knows it', async () => {
  const { id, asked, end } = await asking('form-earlier', 80);
  const { text, choices } = (await asked(1)).waitingForAnswer._0;
  phone.send('answer', { session: id, to: { waitingForAnswer: { _0: { text, choices } } }, text: 'Blue' });
  await asked(2);
  await end();
});

test('a second answer to a question, and a question passed over, are not taken', async () => {
  const { id, asked, answers, end } = await asking('form-twice', 80);
  const first = await asked(1);
  // As from two devices, or a second touch.
  for (const text of ['Green', 'Blue']) phone.send('answer', { session: id, to: first, text });
  await asked(2);
  assert.match((await phone.next('error'))._0, /moved on/);
  window.type(id, '\t');
  phone.send('answer', { session: id, to: await asked(3), text: 'Small' });
  assert.equal(await answers(2000), undefined, 'submitted with a question nobody answered');
  window.type(id, '\r');
  assert.deepEqual(await answers(), [['Green'], [], ['Small']]);
  await end();
});

test('words written in the form before are not added to', async () => {
  const { id, asked, end } = await asking('form-written', 80);
  const first = await asked(1);
  window.type(id, '\x1b[B\x1b[B\x1b[B');
  window.type(id, 'Teal');
  await window.shows(id, 'Teal');
  phone.send('answer', { session: id, to: first, text: 'Purple' });
  assert.match((await phone.next('error'))._0, /does not show that question/);
  // A choice is still picked.
  phone.send('answer', { session: id, to: first, text: 'Green' });
  await asked(2);
  await end();
});

test('an agent typed in a shell is answered, and seen by an app from before 2.0', async () => {
  const { id, asked, end } = await asking('form-typed', 80, { isTyped: true });
  const first = await asked(1);
  const { text, choices } = first.waitingForAnswer._0;
  const earlier = { waitingForAnswer: { _0: { text, choices } } };
  phone.send('noticeSeen', { session: id, state: earlier });
  // Told on as the agent said it, by which the other devices know it.
  assert.deepEqual((await window.next('noticeSeen', ({ session }) => session === id)).state, first);
  phone.send('answer', { session: id, to: earlier, text: 'Blue' });
  await asked(2);
  await end();
});
