// Stands in for Claude Code and Codex: runs the hooks its own configuration holds as the real ones
// were seen to on Windows (docs/AGENT-CLIS.md), when told to by a line typed into it.
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import readline from 'node:readline';

const [name, ...words] = process.argv.slice(2);
const home = process.env.AGENTTERM_HOME;

const claudeHooks = (event) => {
  const { hooks = {} } = JSON.parse(fs.readFileSync(path.join(home, '.claude/settings.json'), 'utf8'));
  return (hooks[event] ?? []).flatMap((group) => group.hooks).map(({ command, args }) => (input) => spawnSync(command, args ?? [], { input, shell: args === undefined }));
};
const codexConfig = path.join(process.env.CODEX_HOME ?? path.join(home, '.codex'), 'config.toml');
const codexHooks = (event) => {
  const lines = fs.readFileSync(codexConfig, 'utf8').split(/\r?\n/);
  return lines
    .map((line, index) => (line === `[[hooks.${event}]]` ? /command = "(.*)" }]$/.exec(lines[index + 1])[1] : undefined))
    .filter(Boolean)
    .map((command) => (input) => spawnSync(process.env.COMSPEC, ['/C', command], { input, windowsHide: true }));
};

if (name === 'codex' && words[0] === 'features') {
  const flag = path.join(path.dirname(codexConfig), 'daemon-off');
  if (words[1] === 'disable') fs.writeFileSync(flag, '');
  if (words[1] === 'enable') fs.rmSync(flag, { force: true });
  if (fs.existsSync(codexConfig) && fs.readFileSync(codexConfig, 'utf8').includes('broken')) {
    console.error('Error: invalid configuration');
    process.exit(1);
  }
  console.log(`daemon_auto_start                        stable             ${!fs.existsSync(flag)}\nhooks                                    stable             true`);
  process.exit(0);
}
if (name === 'codex' && words[0] === 'app-server') {
  console.error('Error: no server is running');
  process.exit(1);
}

const run = name === 'codex' ? codexHooks : claudeHooks;
console.log(`${name} is here`);
for await (const line of readline.createInterface({ input: process.stdin })) {
  // "Stop {…}": that event, told that. "show …", in base64 so that its echo is not taken for it: printed. Anything else is what was typed.
  const [, event, told] = /^([A-Z]\w+) (\{.*\})$/.exec(line) ?? [];
  if (event) {
    const hooks = run(event);
    for (const hook of hooks) {
      const { status, stdout, stderr } = hook(told);
      if (status !== 0 || stdout.length + stderr.length > 0) console.log(`hook failed: ${status} ${stdout}${stderr}`);
    }
    console.log(`${event}: ${hooks.length} ran`);
  } else if (line.startsWith('show ')) {
    console.log(Buffer.from(line.slice(5), 'base64').toString('utf8'));
  } else {
    console.log(`typed <${line}>`);
  }
}
