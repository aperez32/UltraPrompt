// Frame composition: app state -> { lines, cursor }. Pure function of state
// (plus per-entry wrap caches), so a keystroke re-renders in well under 1ms.

import os from 'node:os';
import { Line, plainRow, sty, C, RESET } from './screen.js';
import { wrap, fit, strWidth, sanitize } from './text.js';
import { glitch } from '../persona.js';

const SPIN = '⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏';

// Active palette + copy; swapped per frame when a persona is on.
let K = C;
let PERSONA = null;
const label = (key, fallback) => PERSONA?.labels?.[key] || fallback;
const SIDEBAR_MIN_COLS = 70;
const STATS_MIN_COLS = 104;
const SIDEBAR_W = 24;
const STATS_W = 28;

const shortPath = (p) => {
  const h = os.homedir();
  return p.startsWith(h) ? '~' + p.slice(h.length) : p;
};

const fmtDiff = (d) => (d && (d.added || d.removed) ? `+${d.added} −${d.removed}` : '');
const fmtMs = (ms) => (ms < 60_000 ? `${(ms / 1000).toFixed(1)}s` : `${Math.floor(ms / 60_000)}m${Math.round((ms % 60_000) / 1000)}s`);

// ---- transcript -------------------------------------------------------------

const row = (text, w, style = '') => plainRow(text, w, style);

function wrapStyled(text, w, indent, style, firstPrefix = null, prefixStyle = '') {
  const lines = wrap(text, Math.max(1, w - indent.length));
  return lines.map((l, i) => {
    if (i === 0 && firstPrefix !== null) {
      return new Line(w).add(firstPrefix, prefixStyle).add(l, style).done();
    }
    return row(indent + l, w, style);
  });
}

function renderText(text, w) {
  const out = [];
  let fence = false;
  for (const raw of sanitize(text).split('\n')) {
    if (/^\s*```/.test(raw)) {
      fence = !fence;
      out.push(row('  ' + raw, w, sty.fg(K.faint)));
      continue;
    }
    let style = '';
    if (fence) style = sty.fg(K.code);
    else if (/^#{1,6}\s/.test(raw)) style = sty.bold + sty.fg(K.head);
    out.push(...wrapStyled(raw, w, '  ', style));
  }
  return out;
}

function renderTool(e, w) {
  const icon = e.status === 'run' ? '◌' : e.status === 'ok' ? '✓' : '✗';
  const iconStyle = sty.fg(e.status === 'run' ? K.warn : e.status === 'ok' ? K.ok : K.err);
  const diff = fmtDiff(e.diff);
  const l = new Line(w).add('  ').add(icon + ' ', iconStyle).add(e.name + ' ', sty.fg(K.tool));
  const room = w - l.used - (diff ? strWidth(diff) + 2 : 0);
  l.add(fit(sanitize(e.summary || '').replace(/\n/g, ' '), Math.max(0, room), true), sty.fg(K.muted));
  if (diff) l.right(diff + ' ', sty.fg(K.ok));
  const out = [l.done()];
  if (e.status === 'err' && e.error) out.push(row('      ' + sanitize(e.error).replace(/\n/g, ' '), w, sty.dim + sty.fg(K.err)));
  return out;
}

function renderTurn(e, w) {
  const parts = [fmtMs(e.ms)];
  const d = fmtDiff(e.diff);
  if (d) parts.push(d);
  if (e.cost) parts.push(`$${e.cost.toFixed(4)}`);
  const label = ` ${parts.join(' · ')} `;
  const left = '  ──';
  const fill = Math.max(0, w - strWidth(left + label) - 2);
  return [row(left + label + '─'.repeat(fill), w, sty.fg(e.ok ? K.faint : K.err))];
}

function renderEntry(e, w) {
  switch (e.kind) {
    case 'user':
      return ['', ...wrapStyled(sanitize(e.text), w, '  ', sty.fg(K.user), '› ', sty.bold + sty.fg(K.hot))].map((l) => l || row('', w));
    case 'text': return renderText(e.text, w);
    case 'tool': return renderTool(e, w);
    case 'turn': return renderTurn(e, w);
    case 'error': return wrapStyled(sanitize(e.text), w, '    ', sty.fg(K.err), '  ✗ ', sty.fg(K.err));
    case 'info': return wrapStyled(sanitize(e.text), w, '  ', sty.dim + sty.italic);
  }
  return [];
}

export function entryLines(e, w) {
  const c = e._c;
  const pid = PERSONA?.id || '';
  if (c && c.w === w && c.v === e.v && c.p === pid) return c.lines;
  const lines = renderEntry(e, w);
  e._c = { w, v: e.v, p: pid, lines };
  return lines;
}

const WELCOME = [
  ['ULTRAPROMPT v0', sty.bold + sty.fg(K.hot)],
  ['', ''],
  ['i      prompt            j / k   switch session', ''],
  ['o      new session       1-9     jump to session', ''],
  ['dd     close session     gt/gT   next / prev', ''],
  ['^C     interrupt         ^^/tab  last session', ''],
  ['^D/^U  scroll            :q      quit   :help', ''],
];

function welcome() {
  if (!PERSONA) return WELCOME;
  return [
    [PERSONA.title, sty.bold + sty.fg(K.hot)],
    ...PERSONA.welcome.map((t, i) => [t, i === 0 ? sty.bold + sty.fg(K.warn) : sty.fg(K.accent)]),
    ['', ''],
    ...WELCOME.slice(2),
  ];
}

function renderTranscript(s, w, h) {
  if (!s.entries.length) {
    const lines = welcome();
    const top = Math.max(0, Math.floor((h - lines.length) / 2) - 1);
    const out = [];
    for (let i = 0; i < h; i++) {
      const wl = lines[i - top];
      out.push(wl ? row('  ' + wl[0], w, wl[1] || sty.fg(K.muted)) : row('', w));
    }
    return out;
  }
  // Walk entries bottom-up, only wrapping what is visible.
  const need = h + s.scroll;
  const acc = [];
  let i = s.entries.length - 1;
  for (; i >= 0 && acc.length < need; i--) {
    const ls = entryLines(s.entries[i], w);
    for (let j = ls.length - 1; j >= 0; j--) acc.push(ls[j]);
  }
  const exhausted = i < 0;
  if (exhausted) s.scroll = Math.max(0, Math.min(s.scroll, acc.length - h));
  let visible;
  if (exhausted && acc.length <= h) {
    visible = acc.slice().reverse();
    while (visible.length < h) visible.push(row('', w));
  } else {
    visible = acc.slice(s.scroll, s.scroll + h).reverse();
  }
  if (s.scroll > 0) {
    visible[h - 1] = row(` ↓ ${s.scroll} lines below · G to follow `, w, sty.inverse + sty.fg(K.accent));
  }
  return visible;
}

// ---- side panels ------------------------------------------------------------

function renderSidebar(app, w, h, spin) {
  const out = [];
  out.push(new Line(w).add(' ' + label('sessions', 'SESSIONS'), sty.bold + sty.fg(K.accent)).right(`${app.sessions.length} `, sty.fg(K.muted)).done());
  const room = h - 1;
  let first = 0;
  if (app.active >= room) first = app.active - room + 1;
  for (let r = 0; r < room; r++) {
    const i = first + r;
    const s = app.sessions[i];
    if (!s) { out.push(row('', w)); continue; }
    const act = i === app.active;
    const base = act ? sty.bg(K.sel) : '';
    let status = '', statusStyle = '';
    if (s.status === 'busy') { status = SPIN[spin % SPIN.length]; statusStyle = sty.fg(K.warn); }
    else if (s.unread) { status = '●'; statusStyle = sty.fg(K.accent); }
    else if (s.driver && s.driver.alive) { status = '·'; statusStyle = sty.fg(K.ok); }
    if (s.queue.length) status = `+${s.queue.length} ` + status;
    const l = new Line(w)
      .add(act ? '▌' : ' ', base + sty.fg(K.hot))
      .add(i < 9 ? `${i + 1} ` : '  ', base + sty.fg(K.muted))
      .add(fit(s.name, Math.max(0, w - 5 - strWidth(status)), true), base + (act ? sty.bold : '') + (s.unread ? sty.fg(K.accent) : ''))
      .right(status + ' ', base + statusStyle);
    out.push(l.done(base));
  }
  return out;
}

function kv(label, value, w, valueStyle = sty.bold) {
  return new Line(w).add(' ' + label, sty.fg(K.muted)).right(value + ' ', valueStyle).done();
}

function renderStats(app, w, h) {
  const st = app.stats;
  const now = Date.now();
  const busy = app.sessions.filter((s) => s.status === 'busy').length;
  const lines = [
    new Line(w).add(' ' + label('telemetry', 'TELEMETRY'), sty.bold + sty.fg(K.accent)).done(),
    kv('prompts', String(st.prompts.length), w),
    kv('prompts/sec', st.pps(now).toFixed(4), w, sty.bold + sty.fg(K.hot)),
    kv('pps (60s)', st.ppsWindow(now).toFixed(4), w),
    kv('avg diff', `${st.avgDiff().toFixed(1)} ln`, w),
    new Line(w).add(' lines', sty.fg(K.muted)).right(`+${st.added} `, sty.bold + sty.fg(K.ok)).done(),
    kv('', `−${st.removed}`, w, sty.bold + sty.fg(K.err)),
    kv('spend', `$${st.cost.toFixed(4)}`, w),
    kv('agents', `${busy} busy / ${app.sessions.length}`, w),
    row('', w),
    new Line(w).add(' ' + label('diff', 'DIFF / TURN'), sty.bold + sty.fg(K.accent)).done(),
    row(' ' + (st.sparkline(w - 2) || '·'), w, sty.fg(K.ok)),
  ];
  const out = lines.slice(0, h);
  while (out.length < h) out.push(row('', w));
  return out;
}

// ---- frame ------------------------------------------------------------------

const MODE_BADGE = {
  normal: [' NORMAL ', sty.bold + sty.bg(39) + sty.fg(16)],
  insert: [' INSERT ', sty.bold + sty.bg(48) + sty.fg(16)],
  command: [' COMMAND ', sty.bold + sty.bg(220) + sty.fg(16)],
};
const HINTS = {
  normal: 'i prompt · j/k switch · o new · dd close · ^C stop · :q quit',
  insert: '⏎ send · ⇧⏎/^J newline · ↑↓ history · esc normal',
  command: '',
};

export function renderFrame(app, cols, rows) {
  PERSONA = app.persona || null;
  K = PERSONA ? { ...C, ...PERSONA.colors } : C;
  const hints = PERSONA?.hints || HINTS;
  const s = app.sessions[app.active];
  const mode = app.keymap.mode;
  const spin = app.spin;
  const lines = [];

  const sw = cols >= SIDEBAR_MIN_COLS ? SIDEBAR_W : 0;
  const stw = cols >= STATS_MIN_COLS ? STATS_W : 0;
  const tw = cols - sw - stw - (sw ? 1 : 0) - (stw ? 1 : 0);

  const inputW = Math.max(1, cols - 2);
  const ed = s.editor.layout(inputW);
  const inputH = Math.max(1, Math.min(ed.lines.length, 8, rows - 6));
  const midH = Math.max(0, rows - 3 - inputH);

  // header
  const busy = app.sessions.filter((x) => x.status === 'busy').length;
  // Persona title glitches while agents work (re-seeded on each spinner tick).
  const title = PERSONA ? ` ${busy ? glitch(PERSONA.title, spin, { stutter: 0, corrupt: 0.15 }) : PERSONA.title} ` : ' ULTRAPROMPT ';
  lines.push(
    new Line(cols)
      .add(title, sty.bold + sty.bg(K.hot) + sty.fg(16))
      .add(' ' + s.name, sty.bold)
      .add(' · ' + shortPath(s.cwd), sty.fg(K.muted))
      .add(s.modelName ? ' · ' + s.modelName : '', sty.fg(K.muted))
      .right(`${busy ? busy + ' busy · ' : ''}${app.sessions.length} sessions `, sty.fg(busy ? K.warn : K.muted))
      .done(sty.bg(K.panel)),
  );

  // middle panes
  const side = sw ? renderSidebar(app, sw, midH, spin) : null;
  const main = renderTranscript(s, tw, midH);
  const stats = stw ? renderStats(app, stw, midH) : null;
  const sep = sty.fg(K.faint) + '│' + RESET;
  for (let r = 0; r < midH; r++) {
    lines.push((side ? side[r] + sep : '') + main[r] + (stats ? sep + stats[r] : ''));
  }

  // input separator
  const sl = new Line(cols).add('─ ', sty.fg(K.faint)).add(label('prompt', 'PROMPT') + ' ', sty.bold + sty.fg(mode === 'insert' ? K.ok : K.muted)).add('▸ ' + s.name + ' ', sty.fg(K.muted));
  if (s.status === 'busy') sl.add(`${SPIN[spin % SPIN.length]} working `, sty.fg(K.warn));
  if (s.queue.length) sl.add(`· ${s.queue.length} queued `, sty.fg(K.warn));
  sl.add('─'.repeat(Math.max(0, cols - sl.used)), sty.fg(K.faint));
  lines.push(sl.done());

  // input box
  const start = Math.max(0, Math.min(ed.row - inputH + 1, ed.lines.length - inputH));
  const empty = !s.editor.text;
  for (let r = 0; r < inputH; r++) {
    const l = new Line(cols);
    if (r === 0) l.add('› ', sty.bold + sty.fg(mode === 'insert' ? K.hot : K.faint));
    else l.add('  ');
    if (empty && r === 0 && mode !== 'insert') l.add(PERSONA?.placeholder || 'press i to prompt', sty.fg(K.faint));
    else l.add(ed.lines[start + r] || '');
    lines.push(l.done());
  }

  // status line
  const [badge, badgeStyle] = MODE_BADGE[mode];
  const st = new Line(cols).add(badge, badgeStyle).add(' ');
  let cursor = null;
  if (mode === 'command') {
    st.add(':' + app.keymap.cmd);
    cursor = { row: rows - 1, col: Math.min(cols - 1, strWidth(badge) + 2 + strWidth(app.keymap.cmd)), shape: 'bar' };
  } else if (app.message && app.message.until > Date.now()) {
    const kindStyle = { info: sty.fg(K.accent), warn: sty.fg(K.warn), err: sty.fg(K.err) }[app.message.kind] || '';
    st.add(PERSONA?.glitch ? glitch(app.message.text, app.message.seed || 0) : app.message.text, kindStyle);
  } else {
    st.add(hints[mode] || '', sty.fg(K.faint));
  }
  if (app.keymap.pending) st.right(app.keymap.pending + ' ', sty.bold);
  lines.push(st.done());

  if (mode === 'insert') {
    cursor = { row: 1 + midH + 1 + (ed.row - start), col: Math.min(cols - 1, 2 + ed.col), shape: 'bar' };
  }

  while (lines.length < rows) lines.push(row('', cols));
  return { lines: lines.slice(0, rows), cursor, viewH: midH };
}
