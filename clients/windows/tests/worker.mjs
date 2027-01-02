// Stands in for Claude Code at work: says to its hooks, through the real program, what a line typed into it
// tells. A line is a list in JSON of events that run at once, each with what it is told:
//
//   [["SubagentStart",{"agent_id":"a1","agent_type":"Explore"}],["SubagentStart",{…}]]
//
//   node worker.mjs <agenttermd-cli>
import { spawn } from 'node:child_process';
import readline from 'node:readline';

const [tool] = process.argv.slice(2);
const say = ([event, told]) =>
  new Promise((resolve) => {
    const hook = spawn(tool, ['hook', 'claude', event], { stdio: ['pipe', 'ignore', 'ignore'] });
    hook.on('close', resolve);
    hook.stdin.end(JSON.stringify({ ...told, hook_event_name: event }));
  });

console.log('at work');
let said = 0;
for await (const line of readline.createInterface({ input: process.stdin })) {
  const codes = await Promise.all(JSON.parse(line).map(say));
  said += 1;
  console.log(`said ${said}: ${codes.every((code) => code === 0) ? 'heard' : 'failed'}`);
}
