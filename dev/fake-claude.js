#!/usr/bin/env node
// Stand-in for `claude -p --input-format stream-json --output-format stream-json`.
// Emits the same event shapes as the real CLI (captured from claude 2.1.x).
import readline from 'node:readline';

const args = process.argv.slice(2);
const sid = args[args.indexOf('--session-id') + 1] || args[args.indexOf('--resume') + 1] || 'fake';
const out = (o) => process.stdout.write(JSON.stringify(o) + '\n');
let cost = 0, n = 0;
const tag = (args.includes('--append-system-prompt') ? ' [persona]' : '') + (args.includes('--resume') ? ' [resumed]' : '');

out({ type: 'system', subtype: 'init', session_id: sid, model: 'fake-model', cwd: process.cwd() });
readline.createInterface({ input: process.stdin }).on('line', async (line) => {
  const msg = JSON.parse(line);
  const prompt = msg.message.content;
  n++;
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  if (/slow/.test(prompt)) await sleep(1500);
  out({ type: 'stream_event', event: { type: 'message_start', message: { id: 'm' + n } }, parent_tool_use_id: null });
  if (/edit/.test(prompt)) {
    const id = 'toolu_' + n;
    out({ type: 'assistant', message: { id: 'm' + n, content: [{ type: 'tool_use', id, name: 'Edit', input: { file_path: process.cwd() + '/a.txt', old_string: 'b', new_string: 'x\ny' } }] }, parent_tool_use_id: null });
    out({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: id, content: 'ok', is_error: false }] }, parent_tool_use_id: null,
      tool_use_result: { structuredPatch: [{ lines: [' a', '-b', '+x', '+y', ' c'] }] } });
    out({ type: 'stream_event', event: { type: 'message_start', message: { id: 'm' + n + 'b' } }, parent_tool_use_id: null });
  }
  for (const w of `echo: ${prompt}${tag}`.match(/.{1,4}/g)) {
    out({ type: 'stream_event', event: { type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: w } }, parent_tool_use_id: null });
  }
  cost += 0.01;
  out({ type: 'result', subtype: 'success', is_error: false, duration_ms: 42, total_cost_usd: cost, permission_denials: [], session_id: sid });
});
