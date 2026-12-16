import { test } from 'node:test';
import assert from 'node:assert/strict';
import { renderFrame } from '../src/render/ui.js';
import { strWidth } from '../src/render/text.js';
import { Keymap } from '../src/core/keymap.js';
import { Stats } from '../src/game/stats.js';
import { Session } from '../src/agent/session.js';
import { claude } from '../src/agent/adapters/claude.js';
import { getPersona } from '../src/persona.js';

const strip = (s) => s.replace(/\x1b\[[0-9;?<>]*[ -/]*[@-~]/g, '');

function fakeApp(mode, persona = null) {
  const s = new Session({ adapter: claude, cwd: '/tmp/project-with-a-rather-long-name' });
  const e = (x) => { x.v = 0; s.entries.push(x); };
  e({ kind: 'user', text: 'make it faster 🚀 and 日本語 too, with a very long prompt that will need to wrap across lines' });
  e({ kind: 'text', text: '# Plan\nSure.\n```js\nconst x = 1;\t// tab\n```\nDone — 完了 ✓' });
  e({ kind: 'tool', name: 'Edit', toolKind: 'edit', summary: 'src/some/really/deep/path/file-name.js', status: 'ok', diff: { added: 120, removed: 33 } });
  e({ kind: 'tool', name: 'Bash', toolKind: 'shell', summary: 'npm test', status: 'err', error: 'exit 1: \x1b[31mfailed\x1b[0m' });
  e({ kind: 'error', text: 'denied Bash: rm -rf / (edits-only mode)' });
  e({ kind: 'info', text: 'restored 3 entries' });
  e({ kind: 'turn', ok: true, ms: 12345, diff: { added: 120, removed: 33 }, cost: 0.0421 });
  s.editor.set('line one\nline two with 絵文字 🎉 and more text to wrap around the input box');
  s.status = 'busy';
  s.queue.push('x');
  const km = new Keymap();
  km.mode = mode;
  km.cmd = 'e ~/somewhere';
  const other = new Session({ adapter: claude, cwd: '/tmp/b' });
  other.unread = true;
  return { sessions: [s, other], active: 0, keymap: km, stats: new Stats(), spin: 3, persona: getPersona(persona),
    message: { text: 'your plea waits in my queue (2). how fitting.', kind: 'info', until: Date.now() + 9e9, seed: 5 } };
}

test('every row is exactly `cols` wide at many sizes and modes', () => {
  for (const [mode, persona] of [['normal', null], ['insert', null], ['command', null], ['normal', 'daemon'], ['insert', 'daemon']]) {
    for (const [cols, rows] of [[20, 6], [40, 10], [69, 20], [70, 20], [103, 30], [104, 30], [160, 50], [250, 70]]) {
      const app = fakeApp(mode, persona);
      const { lines, cursor } = renderFrame(app, cols, rows);
      assert.equal(lines.length, rows, `${cols}x${rows} ${mode}: row count`);
      lines.forEach((l, i) => assert.equal(strWidth(strip(l)), cols, `${cols}x${rows} ${mode}: row ${i} width\n${strip(l)}`));
      if (cursor) {
        assert.ok(cursor.row >= 0 && cursor.row < rows && cursor.col >= 0 && cursor.col < cols, `${cols}x${rows} ${mode}: cursor in bounds`);
      }
      // scrolled to the top
      app.sessions[0].scroll = Number.MAX_SAFE_INTEGER;
      const top = renderFrame(app, cols, rows);
      top.lines.forEach((l) => assert.equal(strWidth(strip(l)), cols));
    }
  }
});

test('agent text cannot inject escape sequences', () => {
  const app = fakeApp('normal');
  app.sessions[0].entries.push({ kind: 'text', text: 'evil \x1b[2J\x1b]0;pwned\x07 text', v: 0 });
  const { lines } = renderFrame(app, 120, 30);
  for (const l of lines) assert.ok(!l.includes('\x1b[2J') && !l.includes('\x1b]0;'));
});
