// Stands in for Claude Code asking several questions in one call: draws the form Claude Code 2.1.358 was
// seen to draw and takes the keys it was seen to take, as scripts/test/demo-form.py does on the Mac. Return
// picks the marked choice and goes on, or ticks it where several are taken; Tab and the arrows to the sides
// go between the questions; the last is followed by "Submit answers".
//
//   node form.mjs <agenttermd-cli> <file>
//
// It tells its hooks of the call, and writes what it was answered in the file, a list with a list for each
// question. Then it is done, and stays.
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';

const kQuestions = [
  { question: 'Which color?', header: 'Color', multiSelect: false, options: ['Red', 'Green', 'Blue'] },
  { question: 'Which toppings do you want on the pizza that is ordered for the whole team?', header: 'Toppings', multiSelect: true, options: ['Ham', 'Corn', 'Olive'] },
  { question: 'Which size?', header: 'Size', multiSelect: false, options: ['Small', 'Large'] },
];
const kOwn = 'Type something else';
const kSaidOfEach = 'Says more of it';

const [tool, file] = process.argv.slice(2);
const tell = (event, told) => tool && spawnSync(tool, ['hook', 'claude', event], { input: JSON.stringify({ ...told, hook_event_name: event }) });

const ticked = kQuestions.map(() => new Set());
const own = kQuestions.map(() => '');
let at = 0;
let mark = 0;

const isAtEnd = () => at === kQuestions.length;
const rows = () => (isAtEnd() ? 2 : kQuestions[at].options.length + (kQuestions[at].multiSelect ? 2 : 1));
const answers = () => kQuestions.map(({ options }, index) => [...ticked[index]].sort().map((row) => [...options, own[index]][row]));
function go(to) {
  if (to >= 0 && to <= kQuestions.length) [at, mark] = [to, 0];
}

/** One key: true once the form is submitted, false when it is left. */
function press(key) {
  if (key === '\x1b') return false;
  if (key === '\x1b[A') mark = Math.max(0, mark - 1);
  else if (key === '\x1b[B') mark = Math.min(rows() - 1, mark + 1);
  else if (key === '\x1b[C' || key === '\t') go(at + 1);
  else if (key === '\x1b[D') go(at - 1);
  else if (isAtEnd()) return key === '\r' ? mark === 0 : undefined;
  else answer(key);
  return undefined;
}

function answer(key) {
  const { options, multiSelect } = kQuestions[at];
  if (key === '\r') {
    if (multiSelect && mark <= options.length) {
      if (!ticked[at].delete(mark)) ticked[at].add(mark);
      return;
    }
    if (!multiSelect) {
      if (mark === options.length && !own[at]) return;
      ticked[at] = new Set([mark]);
    }
    go(at + 1);
  } else if (mark === options.length) {
    own[at] = key === '\x7f' ? own[at].slice(0, -1) : own[at] + key;
    if (multiSelect) ticked[at].add(mark);
  }
}

function wrapped(text, width) {
  const lines = [''];
  for (const word of text.split(' ')) {
    if (lines.at(-1) && lines.at(-1).length + 1 + word.length > width) lines.push('');
    lines.push(`${lines.pop()} ${word}`.trim());
  }
  return lines;
}

function draw() {
  const width = Math.max(20, process.stdout.columns);
  const sign = (row) => (row === mark ? '❯' : ' ');
  const lines = ['❯ Ask me what you need to know', '─'.repeat(width), `  Ask  ${kQuestions.map(({ header }, index) => header + (ticked[index].size ? ' ✔' : '')).join('   ')}   Submit`];
  if (isAtEnd()) {
    answers().forEach((given, index) => lines.push(`  ${kQuestions[index].header}: ${given.join(', ')}`));
    lines.push('', `  ${sign(0)} 1. Submit answers`, `  ${sign(1)} 2. Cancel`);
  } else {
    const { question, options, multiSelect } = kQuestions[at];
    const asked = wrapped(question, width - 6);
    lines.push(...asked.map((line) => `  ${asked.length > 1 ? '│ ' : ''}${line}`), '');
    [...options, own[at] || kOwn].forEach((choice, row) => {
      lines.push(`  ${sign(row)} ${row + 1}. ${multiSelect ? (ticked[at].has(row) ? '[✔] ' : '[ ] ') : ''}${choice}`);
      if (row < options.length) lines.push(`       ${kSaidOfEach}`);
    });
    if (multiSelect) lines.push(`  ${sign(options.length + 1)}    Next`);
  }
  lines.push('', '  enter to select · esc to cancel');
  process.stdout.write(`\x1b[2J\x1b[H${lines.join('\r\n')}`);
}

process.stdin.setRawMode(true);
process.stdin.setEncoding('utf8');
tell('SessionStart', {});
draw();
const questions = kQuestions.map((one) => ({ ...one, options: one.options.map((label) => ({ label, description: kSaidOfEach })) }));
for (const event of ['PreToolUse', 'PermissionRequest']) tell(event, { tool_name: 'AskUserQuestion', tool_input: { questions } });

let isOver = false;
process.stdin.on('data', (received) => {
  if (isOver) return;
  let ended;
  // eslint-disable-next-line no-control-regex
  for (const key of received.match(/\x1b\[[A-D]|\x1b|[\r\t\x7f]|[^\x00-\x1f\x7f]+/g) ?? []) {
    ended = press(key);
    if (ended !== undefined) break;
  }
  if (ended === undefined) return draw();
  isOver = true;
  if (ended) {
    // Put in place whole: the test looks for it all the while.
    fs.writeFileSync(`${file}.new`, JSON.stringify(answers()));
    fs.renameSync(`${file}.new`, file);
  }
  process.stdout.write("\x1b[2J\x1b[H⏺ Answered Claude's questions\r\n\r\n❯ ");
  tell('PostToolUse', { tool_name: 'AskUserQuestion' });
  setTimeout(() => tell('Stop', { last_assistant_message: ended ? 'All answered.' : 'Never mind.' }), 500);
});
