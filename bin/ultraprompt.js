#!/usr/bin/env node
import path from 'node:path';
import fs from 'node:fs';
import { App } from '../src/app.js';
import { PERSONAS } from '../src/persona.js';

const USAGE = `ultraprompt [dir] [options]

  --model <name>   model for new agent processes (e.g. opus, sonnet, haiku)
  --persona <name> give the agent a character: daemon, or off (experimental)
  --no-warm        don't keep a pre-spawned agent process ready
  --fresh          ignore saved sessions for this launch
  -h, --help       show this help
  -v, --version    print version`;

const args = process.argv.slice(2);
const opts = { cwd: process.cwd(), warm: true, fresh: false, model: undefined, persona: undefined };
for (let i = 0; i < args.length; i++) {
  const a = args[i];
  if (a === '-h' || a === '--help') { console.log(USAGE); process.exit(0); }
  else if (a === '-v' || a === '--version') {
    const pkg = JSON.parse(fs.readFileSync(new URL('../package.json', import.meta.url), 'utf8'));
    console.log(pkg.version); process.exit(0);
  }
  else if (a === '--model') opts.model = args[++i];
  else if (a.startsWith('--model=')) opts.model = a.slice(8);
  else if (a === '--persona') opts.persona = args[++i] === 'off' ? null : args[i];
  else if (a.startsWith('--persona=')) opts.persona = a.slice(10) === 'off' ? null : a.slice(10);
  else if (a === '--no-warm') opts.warm = false;
  else if (a === '--fresh') opts.fresh = true;
  else if (!a.startsWith('-')) opts.cwd = path.resolve(a);
  else { console.error(`unknown option: ${a}\n\n${USAGE}`); process.exit(2); }
}

if (opts.persona && !PERSONAS[opts.persona]) {
  console.error(`unknown persona: ${opts.persona} (options: ${Object.keys(PERSONAS).join(', ')}, off)`);
  process.exit(2);
}
if (!process.stdin.isTTY || !process.stdout.isTTY) {
  console.error('ultraprompt needs an interactive terminal');
  process.exit(1);
}
try {
  if (!fs.statSync(opts.cwd).isDirectory()) throw new Error();
} catch {
  console.error(`not a directory: ${opts.cwd}`);
  process.exit(1);
}

const app = new App(opts);
const bail = (err) => {
  try { app.screen.leave(); process.stdin.setRawMode(false); } catch {}
  if (err) console.error(err?.stack || err);
  process.exit(err ? 1 : 0);
};
process.on('uncaughtException', bail);
process.on('unhandledRejection', bail);
process.on('SIGTERM', () => app.quit());
process.on('SIGHUP', () => app.quit());
app.start();
