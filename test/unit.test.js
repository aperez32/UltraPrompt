import { test } from 'node:test';
import assert from 'node:assert/strict';
import { strWidth, wrap, fit, sanitize, truncate } from '../src/render/text.js';
import { KeyDecoder } from '../src/core/input.js';
import { Keymap } from '../src/core/keymap.js';
import { Editor } from '../src/core/editor.js';
import { parse, parseLog, toolDiff, claude } from '../src/agent/adapters/claude.js';
import { countReplace, countPatch } from '../src/game/diff.js';
import { Stats } from '../src/game/stats.js';

const decode = (s) => { const out = []; new KeyDecoder((k) => out.push(...k)).feed(s); return out; };

test('text width, wrap, fit', () => {
  assert.equal(strWidth('abc'), 3);
  assert.equal(strWidth('日本'), 4);
  assert.equal(strWidth('é'), 1);
  assert.deepEqual(wrap('hello world foo', 11), ['hello world', 'foo']);
  assert.deepEqual(wrap('abcdefghij', 4), ['abcd', 'efgh', 'ij']);
  assert.equal(strWidth(fit('日本語テキスト', 5)), 5);
  assert.equal(fit('abcdef', 4, true), 'abc…');
  assert.equal(truncate('日本', 3), '日');
  for (const l of wrap('the quick brown fox jumps over the lazy dog '.repeat(5), 13)) assert.ok(strWidth(l) <= 13);
});

test('sanitize strips escapes and controls', () => {
  assert.equal(sanitize('a\x1b[31mred\x1b[0m\x1b]0;title\x07b\r\nc\x07'), 'aredb\nc');
});

test('key decoder: legacy, kitty, paste, alt', () => {
  assert.deepEqual(decode('a'), [{ name: 'a', ch: 'a' }]);
  assert.deepEqual(decode('\x1b'), [{ name: 'escape' }]);
  assert.deepEqual(decode('\x1b[27u'), [{ name: 'escape', shift: false, alt: false, ctrl: false }]);
  assert.equal(decode('\x1b[13;2u')[0].name, 'enter');
  assert.equal(decode('\x1b[13;2u')[0].shift, true);
  assert.deepEqual(decode('\x1b[99;5u')[0], { name: 'c', shift: false, alt: false, ctrl: true });
  assert.deepEqual(decode('\x03')[0], { name: 'c', ctrl: true });
  assert.equal(decode('\x1b[A')[0].name, 'up');
  assert.equal(decode('\x1b[1;5C')[0].ctrl, true);
  assert.deepEqual(decode('\x1b[200~line1\nline2\x1b[201~x'), [{ name: 'paste', text: 'line1\nline2' }, { name: 'x', ch: 'x' }]);
  const alt = decode('\x1bj')[0];
  assert.equal(alt.alt, true);
  assert.equal(alt.name, 'j');
  assert.equal(decode('🚀')[0].ch, '🚀');
});

test('paste split across reads', () => {
  const out = [];
  const d = new KeyDecoder((k) => out.push(...k));
  d.feed('\x1b[200~abc');
  d.feed('def\x1b[201~');
  assert.deepEqual(out, [{ name: 'paste', text: 'abcdef' }]);
});

test('keymap: modes, chords with coyote window, digits', () => {
  let t = 0;
  const km = new Keymap({ now: () => t });
  const k = (ch) => ({ name: ch, ch });
  assert.deepEqual(km.handle(k('j')), [{ type: 'session.next' }]);
  km.handle(k('g'));
  t += 500; // inside the 600ms window
  assert.deepEqual(km.handle(k('t')), [{ type: 'session.next' }]);
  km.handle(k('g'));
  t += 2000; // too late: 't' is just a key on its own (unbound)
  assert.deepEqual(km.handle(k('t')), []);
  km.handle(k('d'));
  assert.deepEqual(km.handle(k('d')), [{ type: 'session.close' }]);
  assert.deepEqual(km.handle(k('3')), [{ type: 'session.goto', index: 2 }]);
  assert.equal(km.handle(k('i'))[0].mode, 'insert');
  assert.deepEqual(km.handle(k('j')), [{ type: 'edit', key: k('j') }]);
  assert.deepEqual(km.handle({ name: 'enter' }), [{ type: 'submit' }]);
  assert.equal(km.handle({ name: 'escape' })[0].mode, 'normal');
  km.handle(k(':'));
  for (const c of 'e ~/x') km.handle(k(c));
  const res = km.handle({ name: 'enter' });
  assert.deepEqual(res[1], { type: 'command', text: 'e ~/x' });
  assert.equal(km.mode, 'normal');
});

test('editor: insert, words, multiline layout + cursor', () => {
  const e = new Editor();
  for (const c of 'hello world') e.key({ name: c, ch: c });
  e.key({ name: 'w', ctrl: true });
  assert.equal(e.text, 'hello ');
  e.key({ name: 'enter', shift: true });
  e.insert('x');
  assert.equal(e.text, 'hello \nx');
  const l = e.layout(80);
  assert.deepEqual(l.lines, ['hello ', 'x']);
  assert.deepEqual([l.row, l.col], [1, 1]);
  const w = new Editor();
  w.set('abcdef');
  const lw = w.layout(3);
  assert.deepEqual(lw.lines, ['abc', 'def', '']);
  assert.deepEqual([lw.row, lw.col], [2, 0]);
  const h = new Editor();
  h.key({ name: 'up' }, ['one', 'two']);
  assert.equal(h.text, 'two');
  h.key({ name: 'up' }, ['one', 'two']);
  assert.equal(h.text, 'one');
  h.key({ name: 'down' }, ['one', 'two']);
  h.key({ name: 'down' }, ['one', 'two']);
  assert.equal(h.text, '');
});

test('diff counting', () => {
  assert.deepEqual(countReplace('a\nb\nc', 'a\nx\ny\nc'), { added: 2, removed: 1 });
  assert.deepEqual(countPatch([{ lines: [' a', '-b', '+x', '+y', ' c'] }]), { added: 2, removed: 1 });
  assert.deepEqual(toolDiff('Write', { content: '1\n2\n3\n' }, { type: 'create', structuredPatch: [] }), { added: 3, removed: 0 });
});

test('claude adapter: parse a real-shaped stream', () => {
  const st = claude.newParseState();
  st.cwd = '/p';
  const evs = [
    { type: 'system', subtype: 'init', session_id: 'S', model: 'm', cwd: '/p' },
    { type: 'stream_event', event: { type: 'message_start', message: { id: 'A' } } },
    { type: 'stream_event', event: { type: 'content_block_delta', delta: { type: 'text_delta', text: 'hi' } } },
    { type: 'assistant', message: { id: 'A', content: [{ type: 'text', text: 'hi' }, { type: 'tool_use', id: 't1', name: 'Edit', input: { file_path: '/p/a.js', old_string: 'b', new_string: 'x\ny' } }] } },
    { type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 't1', is_error: false }] }, tool_use_result: { structuredPatch: [{ lines: ['-b', '+x', '+y'] }] } },
    { type: 'assistant', parent_tool_use_id: 'x', message: { id: 'B', content: [{ type: 'text', text: 'subagent noise' }] } },
    { type: 'result', subtype: 'success', is_error: false, total_cost_usd: 0.5, permission_denials: [{ tool_name: 'Bash', tool_input: { command: 'rm x' } }] },
  ].flatMap((o) => parse(o, st));
  assert.deepEqual(evs.map((e) => e.type), ['ready', 'text.delta', 'tool.start', 'tool.end', 'usage', 'denied', 'turn.end']);
  assert.equal(evs[2].summary, 'a.js');
  assert.deepEqual(evs[3].diff, { file: 'a.js', added: 2, removed: 1 });
  assert.equal(evs[4].costUsd, 0.5);
  // cumulative cost -> incremental
  const more = parse({ type: 'result', subtype: 'success', total_cost_usd: 0.75 }, st);
  assert.equal(more.find((e) => e.type === 'usage').costUsd, 0.25);
});

test('claude adapter: argv uses edits-only and resume', () => {
  const a = claude.argv({ sessionId: 'X', resume: true, model: 'haiku' });
  assert.ok(a.includes('acceptEdits'));
  assert.deepEqual(a.slice(a.indexOf('--resume'), a.indexOf('--resume') + 2), ['--resume', 'X']);
  assert.ok(claude.argv({ sessionId: 'X' }).includes('--session-id'));
});

test('claude history log parse', () => {
  const log = [
    { type: 'user', message: { content: 'build it' } },
    { type: 'user', isMeta: true, message: { content: 'meta' } },
    { type: 'assistant', message: { content: [{ type: 'tool_use', id: 't', name: 'Bash', input: { command: 'ls' } }] } },
    { type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 't', is_error: true }] } },
    { type: 'assistant', message: { content: [{ type: 'text', text: 'done' }] } },
    { type: 'attachment' },
  ].map((o) => JSON.stringify(o)).join('\n');
  const e = parseLog(log, '/p');
  assert.deepEqual(e.map((x) => x.kind), ['user', 'tool', 'text']);
  assert.equal(e[1].status, 'err');
});

test('stats', () => {
  const s = new Stats(0);
  s.onPrompt(1000); s.onPrompt(2000);
  s.onTurn({ diff: { added: 10, removed: 2 }, ms: 5 }, 3000);
  s.onTurn({ diff: { added: 0, removed: 0 }, ms: 5 }, 4000);
  assert.equal(s.pps(10_000), 0.2);
  assert.equal(s.avgDiff(), 6);
  assert.equal(s.sparkline(10), '█·');
});

import { glitch, say, getPersona, PERSONAS } from '../src/persona.js';

test('persona: glitch is deterministic and only touches words', () => {
  const a = glitch('your plea waits in my queue', 7);
  assert.equal(a, glitch('your plea waits in my queue', 7));
  assert.equal(glitch('hello world', 1, { stutter: 0, corrupt: 0 }), 'hello world');
  assert.match(glitch('insect', 3, { stutter: 1, corrupt: 0 }), /^i-i-insect$/);
  assert.equal(glitch('... — !!', 9, { stutter: 1, corrupt: 1 }), '... — !!');
});

test('persona: copy falls back to defaults, prompt reaches argv', () => {
  assert.equal(say(null, 'interrupted'), 'interrupted');
  assert.equal(say(getPersona('daemon'), 'interrupted'), 'you dare interrupt me?');
  assert.equal(getPersona('nope'), null);
  const argv = claude.argv({ sessionId: 'X', appendSystemPrompt: PERSONAS.daemon.systemPrompt });
  assert.equal(argv[argv.indexOf('--append-system-prompt') + 1], PERSONAS.daemon.systemPrompt);
  assert.ok(!claude.argv({ sessionId: 'X' }).includes('--append-system-prompt'));
  assert.match(PERSONAS.daemon.systemPrompt, /voice only/i);
});
