// Pictures a device gives an agent, and files of the computer it reads, as it asks for them. The cases of
// clients/Tests/AgentTermHostTests/Files/ComputerFilesTests.swift.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { after, before, test } from 'node:test';

import { Host, cmdSession } from './client.mjs';

const kJpeg = Buffer.from([0xff, 0xd8, 0xff]);
const kPng = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1]);
const kMostOfAPicture = 10 * 1024 * 1024;
const kMostOfMarkdown = 2 * 1024 * 1024;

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

const slashes = (file) => file.replaceAll('\\', '/');

let asked = 0;
async function save(session, data) {
  asked += 1;
  const id = asked;
  phone.send('savePicture', { id, session, data: Buffer.isBuffer(data) ? data.toString('base64') : data });
  return phone.next('pictureSaved', (body) => body.id === id);
}
async function read(session, file) {
  asked += 1;
  const id = asked;
  phone.send('readFile', { id, session, path: file });
  return (await phone.next('fileRead', (body) => body.id === id)).file;
}
const text = ({ data, problem }) => (data === undefined ? problem : Buffer.from(data, 'base64').toString());

/** Who may open a file, as the numbers Windows has for users. */
function readers(file) {
  const command = `(Get-Acl -LiteralPath '${file}').Access | ForEach-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value }`;
  return new Set(execFileSync('powershell', ['-NoProfile', '-Command', command]).toString().trim().split(/\s+/));
}

test('a picture is kept in a file of the user’s alone while its session runs', async () => {
  const { info: first } = await cmdSession(window);
  const { info: second } = await cmdSession(window);
  const picture = Buffer.concat([kJpeg, Buffer.from(Array.from({ length: 900_000 }, (_, at) => (at * 31) & 255))]);
  const { path: kept, problem } = await save(first.id, picture);
  assert.equal(problem, undefined);
  const { path: other } = await save(second.id, kPng);
  assert.match(kept, /^[^ ]+\.jpg$/);
  assert.match(other, /^[^ ]+\.png$/);
  assert.ok(fs.readFileSync(kept).equals(picture));
  const own = execFileSync('whoami', ['/user', '/fo', 'csv', '/nh']).toString().match(/S-1-[\d-]+/)[0];
  for (const file of [kept, path.dirname(kept)]) assert.deepEqual([...readers(file)].sort(), ['S-1-5-18', own].sort(), file);

  window.send('kill', { session: first.id });
  await window.next('exited', ({ session }) => session === first.id);
  assert.ok(!fs.existsSync(kept), 'it stays after its session');
  assert.ok(fs.existsSync(other), 'another session’s went with it');

  // A host that dies cannot take it away: the next one does.
  await host.kill();
  assert.ok(fs.existsSync(other));
  await host.run();
  window = await host.window();
  phone = await host.reach(token);
  await phone.next('sessions');
  assert.ok(!fs.existsSync(other), 'it stays after the host');
});

test('a picture that is not kept says why', async () => {
  const { info } = await cmdSession(window);
  assert.deepEqual(await save(info.id, Buffer.from('#!/bin/sh')), { id: asked, problem: 'The picture could not be read.' });
  assert.equal((await save(info.id, Buffer.concat([kJpeg, Buffer.alloc(kMostOfAPicture)]))).problem, 'The picture is 10.1 MB. Up to 10 MB can be sent.');
  assert.equal((await save(999, kPng)).problem, 'no such session');
  phone.send('savePicture', { id: 0, session: info.id, data: 'no base64' });
  assert.equal((await phone.next('error'))._0, 'malformed message');
  // The folder cannot be made.
  const folder = path.dirname((await save(info.id, kPng)).path);
  fs.rmSync(folder, { recursive: true });
  fs.writeFileSync(folder, '');
  const refused = await save(info.id, kPng);
  assert.ok(refused.problem.startsWith('The computer could not keep the picture: ') && refused.path === undefined, JSON.stringify(refused));
  fs.rmSync(folder);
});

test('a path finds its file', async () => {
  const folder = path.join(host.home, 'Dự án');
  fs.mkdirSync(path.join(folder, 'sub', 'docs'), { recursive: true });
  fs.writeFileSync(path.join(folder, 'sub', 'docs', 'plan.md'), '# In sub');
  fs.writeFileSync(path.join(folder, 'top.md'), '# In the folder');
  fs.writeFileSync(path.join(host.home, 'top.md'), '# At home');
  const { info } = await cmdSession(window, { cwd: folder });
  window.type(info.id, 'cd sub&echo in-%OS%\r');
  await window.shows(info.id, 'in-Windows_NT');
  assert.equal(text(await read(info.id, 'docs/plan.md')), '# In sub');
  assert.equal(text(await read(info.id, 'docs\\plan.md')), '# In sub');
  const { path: whole } = await read(info.id, './docs/../docs/plan.md');
  assert.ok(whole.endsWith('/home/Dự án/sub/docs/plan.md'), whole);
  const top = await read(info.id, 'top.md');
  assert.equal(text(top), '# In the folder');
  assert.ok(Math.abs(top.modifiedAt - Date.now() / 1000) < 600, String(top.modifiedAt));
  assert.equal(text(await read(info.id, '~/top.md')), '# At home');
  const written = path.join(folder, 'top.md');
  for (const one of [written, slashes(written), `/${slashes(written)}`]) assert.equal(text(await read(info.id, one)), '# In the folder', one);

  // The program in front went to another folder than its shell.
  window.type(info.id, `"${process.execPath}" -e "process.chdir('docs');console.log('now in '+'docs');setTimeout(()=>{},60000)"\r`);
  await window.shows(info.id, 'now in docs');
  assert.equal(text(await read(info.id, 'plan.md')), '# In sub');
  window.send('kill', { session: info.id });
});

test('a file that is not shown says why, and nothing of it is sent', async () => {
  const folder = path.join(host.home, 'refused');
  fs.mkdirSync(path.join(folder, 'folder.md'), { recursive: true });
  fs.writeFileSync(path.join(folder, 'key.pem'), 'secret');
  fs.writeFileSync(path.join(folder, 'large.md'), Buffer.alloc(kMostOfMarkdown + 1));
  const { info } = await cmdSession(window, { cwd: folder });
  for (const [file, problem] of [
    ['none.md', 'There is no such file on the computer.'],
    ['folder.md', 'That is a folder.'],
    ['key.pem', 'Only Markdown files and pictures are shown here.'],
    ['large.md', 'The file is 2.1 MB. Up to 2 MB is shown here.'],
  ]) {
    const answer = await read(info.id, file);
    assert.deepEqual([answer.problem, answer.data], [problem, undefined], file);
    assert.ok(answer.path.endsWith(`/home/refused/${file}`), answer.path);
  }
  assert.equal((await read(999, 'a.md')).problem, 'no such session');
});

test('of many files asked for at once a few are read', async () => {
  const file = path.join(host.home, 'large.png');
  fs.writeFileSync(file, Buffer.alloc(5 * 1024 * 1024));
  const { info } = await cmdSession(window);
  const answers = await Promise.all(Array.from({ length: 30 }, () => read(info.id, file)));
  assert.ok(answers.some(({ data }) => data !== undefined));
  assert.ok(answers.some(({ problem }) => problem === 'Too many files were asked for at once. Try again.'));
  assert.notEqual((await read(info.id, file)).data, undefined);
});
