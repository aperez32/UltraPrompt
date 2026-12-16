// Wiring. Hot path: stdin -> decoder -> keymap -> dispatch -> renderNow().
// Agent output is coalesced and rendered at most every 16ms.

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { KeyDecoder } from './core/input.js';
import { Keymap } from './core/keymap.js';
import { Screen } from './render/screen.js';
import { renderFrame } from './render/ui.js';
import { Session } from './agent/session.js';
import { WarmPool } from './agent/pool.js';
import { claude } from './agent/adapters/claude.js';
import { Stats } from './game/stats.js';
import { loadState, saveState, saveStateNow } from './store/persist.js';
import { getPersona, say, PERSONAS } from './persona.js';

const UNDO_MS = 10_000;
const DEBUG = process.env.ULTRAPROMPT_DEBUG;
const debug = DEBUG ? (...a) => fs.appendFileSync(DEBUG, a.map((x) => (typeof x === 'string' ? x : JSON.stringify(x))).join(' ') + '\n') : () => {};
const HISTORY_MAX = 200;
const ADAPTERS = { claude };

// Canonical directory, so symlinked paths (/var vs /private/var, ~/link) match.
const realDir = (p) => { try { return fs.realpathSync(p); } catch { return p; } };

const HELP = `keys (normal mode)
  i a ⏎        insert mode (type a prompt)      esc   back to normal
  j k ↑ ↓      next / prev session              1-9   jump to session
  gt gT        next / prev session              tab ^^  last session
  o            new session (same dir)           dd    close session
  u            undo close / pull back queued prompt
  ^D ^U ^E ^Y  scroll   gg G  top / bottom      ^C    interrupt agent
  ZZ :q        quit (ZQ :q! to force)
commands
  :e <dir>  new session in dir     :rename <name>   :b <n>   :bn :bp   :bd
  :resume <session-id>             :ls              :help
  :persona <${Object.keys(PERSONAS).join('|')}|off>   give the agent a character (experimental)`;

export class App {
  constructor({ cwd, model, persona, warm = true, fresh = false, stdin = process.stdin, stdout = process.stdout }) {
    this.cwd = realDir(cwd);
    // Shared by the pool and every session; bump `gen` to make processes stale.
    this.agentOpts = { model, appendSystemPrompt: undefined, gen: 0 };
    this.personaArg = persona; // from --persona, overrides the saved setting
    this.persona = null;
    this.fresh = fresh;
    this.stdin = stdin;
    this.stdout = stdout;
    this.adapter = claude;
    this.screen = new Screen(stdout);
    this.keymap = new Keymap();
    this.stats = new Stats();
    this.pool = new WarmPool({ adapter: this.adapter, cwd: this.cwd, agentOpts: this.agentOpts, enabled: warm });
    this.sessions = [];
    this.active = 0;
    this.prevActive = 0;
    this.history = [];
    this.message = null;
    this.closed = null;
    this.spin = 0;
    this.spinTimer = null;
    this.renderTimer = null;
    this.viewH = 10;
    this.quitting = false;
  }

  cur() { return this.sessions[this.active]; }

  // ---- lifecycle ------------------------------------------------------------

  start() {
    const saved = this.fresh ? null : loadState();
    if (saved?.sessions) {
      for (const s of saved.sessions) {
        if (s.adapter && !ADAPTERS[s.adapter]) continue;
        if (!s.cwd || !fs.existsSync(s.cwd)) continue;
        this.addSession(s);
      }
      this.history = Array.isArray(saved.history) ? saved.history.slice(-HISTORY_MAX) : [];
    }
    this.applyPersona(this.personaArg ?? saved?.settings?.persona ?? null);
    let idx = this.sessions.findIndex((s) => s.cwd === this.cwd);
    const savedActive = this.sessions[saved?.active];
    if (savedActive && savedActive.cwd === this.cwd) idx = saved.active;
    if (idx < 0) {
      this.addSession({ cwd: this.cwd });
      idx = this.sessions.length - 1;
    }
    this.active = this.prevActive = idx;

    this.stdin.setRawMode(true);
    this.stdin.setEncoding('utf8');
    const decoder = new KeyDecoder((keys) => this.onKeys(keys));
    this.stdin.on('data', (d) => decoder.feed(d));
    this.stdin.resume();
    this.stdout.on('resize', () => { this.screen.invalidate(); this.renderNow(); });

    this.screen.enter();
    this.renderNow();
    // Everything not needed for the first frame happens after it.
    setImmediate(() => {
      this.pool.fill();
      this.cur().loadHistory();
      this.persist();
    });
  }

  quit() {
    debug('quit');
    if (this.quitting) return;
    this.quitting = true;
    this.pool.dispose();
    for (const s of this.sessions) s.close();
    saveStateNow(this.snapshot());
    this.screen.leave();
    try { this.stdin.setRawMode(false); } catch {}
    process.exit(0);
  }

  snapshot() {
    return {
      version: 1, active: this.active, settings: { persona: this.persona?.id || null },
      sessions: this.sessions.map((s) => s.toJSON()), history: this.history.slice(-HISTORY_MAX),
    };
  }

  persist() { saveState(this.snapshot()); }

  // ---- sessions -------------------------------------------------------------

  addSession(opts, at = this.sessions.length) {
    opts = { ...opts, cwd: realDir(opts.cwd) };
    const adapter = ADAPTERS[opts.adapter] || this.adapter;
    const names = new Set(this.sessions.map((s) => s.name));
    let name = opts.name || path.basename(opts.cwd) || opts.cwd;
    if (!opts.name && names.has(name)) {
      let n = 2;
      while (names.has(`${name}#${n}`)) n++;
      name = `${name}#${n}`;
    }
    const s = new Session({ ...opts, name, adapter, pool: this.pool, agentOpts: this.agentOpts });
    s.on('change', () => this.invalidate());
    s.on('agent', (ev) => this.onAgent(s, ev));
    s.on('persist', () => this.persist());
    this.sessions.splice(at, 0, s);
    if (this.sessions.length > 1 && at <= this.active) this.active++;
    return s;
  }

  switchTo(i) {
    if (i < 0 || i >= this.sessions.length || i === this.active) return;
    this.prevActive = this.active;
    this.active = i;
    const s = this.cur();
    s.unread = false;
    s.loadHistory();
    this.persist();
  }

  newSession(cwd) {
    const s = this.addSession({ cwd }, this.active + 1);
    this.switchTo(this.sessions.indexOf(s));
    if (cwd !== this.pool.cwd) this.pool.retarget(cwd);
    this.persist();
    return s;
  }

  closeSession() {
    const s = this.cur();
    s.close();
    this.closed = { session: s, index: this.active, at: Date.now() };
    this.sessions.splice(this.active, 1);
    if (!this.sessions.length) this.addSession({ cwd: this.cwd });
    this.active = Math.min(this.active, this.sessions.length - 1);
    this.prevActive = Math.min(this.prevActive, this.sessions.length - 1);
    this.cur().unread = false;
    this.cur().loadHistory();
    this.flash(this.say('closed', s.name), 'warn');
    this.persist();
  }

  undo() {
    if (this.closed && Date.now() - this.closed.at < UNDO_MS) {
      const { session, index } = this.closed;
      this.closed = null;
      const at = Math.min(index, this.sessions.length);
      this.sessions.splice(at, 0, session);
      this.prevActive = this.active >= at ? this.active + 1 : this.active;
      this.active = at;
      this.flash(this.say('restored', session.name));
      this.persist();
      return;
    }
    const text = this.cur().unqueue();
    if (text !== undefined) {
      this.cur().editor.set(text);
      this.flash('pulled back queued prompt');
      return;
    }
    this.flash(this.say('nothingToUndo'), 'warn');
  }

  // ---- events ---------------------------------------------------------------

  onAgent(s, ev) {
    if (ev.type !== 'text.delta') debug('agent', s.name, ev.type, ev.type === 'exit' ? ev : '');
    switch (ev.type) {
      case 'turn.start': this.stats.onPrompt(); break;
      case 'usage': this.stats.onCost(ev.costUsd); break;
      case 'turn.done':
        this.stats.onTurn(ev);
        if (s !== this.cur()) {
          s.unread = true;
          this.flash(this.say(ev.ok ? 'finished' : 'stopped', s.name), ev.ok ? 'info' : 'warn');
        }
        break;
    }
    this.updateSpinner();
  }

  updateSpinner() {
    const busy = this.sessions.some((s) => s.status === 'busy');
    if (busy && !this.spinTimer) {
      this.spinTimer = setInterval(() => { this.spin++; this.invalidate(); }, 80);
    } else if (!busy && this.spinTimer) {
      clearInterval(this.spinTimer);
      this.spinTimer = null;
    }
  }

  say(key, ...args) { return say(this.persona, key, ...args); }

  // Switch persona: new agent processes get the new system prompt. Existing
  // ones are replaced lazily the next time they're used (conversation resumes).
  applyPersona(id) {
    const p = getPersona(id);
    if ((p?.id || null) === (this.persona?.id || null) && this.agentOpts.gen > 0) return;
    this.persona = p;
    this.agentOpts.appendSystemPrompt = p?.systemPrompt;
    this.agentOpts.gen++;
    if (this.agentOpts.gen > 1) this.pool.reset();
  }

  flash(text, kind = 'info', ms = 3000) {
    this.message = { text, kind, until: Date.now() + ms, seed: Date.now() };
    setTimeout(() => this.invalidate(), ms + 10).unref?.();
  }

  onKeys(keys) {
    for (const k of keys) {
      const actions = this.keymap.handle(k);
      debug('key', k, '->', actions);
      for (const a of actions) this.dispatch(a);
    }
    this.renderNow();
  }

  dispatch(a) {
    const s = this.cur();
    switch (a.type) {
      case 'mode':
        if (a.mode === 'insert') s.ensureDriver(); // warm on intent
        break;
      case 'edit': s.editor.key(a.key, this.history); break;
      case 'submit': {
        const text = s.editor.text;
        if (!text.trim()) break;
        s.editor.clear();
        if (this.history[this.history.length - 1] !== text) this.history.push(text);
        if (this.history.length > HISTORY_MAX) this.history.shift();
        s.scroll = 0;
        if (s.submit(text) === 'queued') this.flash(this.say('queued', s.queue.length));
        this.updateSpinner();
        this.persist();
        break;
      }
      case 'session.next': this.switchTo((this.active + 1) % this.sessions.length); break;
      case 'session.prev': this.switchTo((this.active - 1 + this.sessions.length) % this.sessions.length); break;
      case 'session.goto': this.switchTo(a.index); break;
      case 'session.alternate': this.switchTo(this.prevActive); break;
      case 'session.new': this.newSession(s.cwd); break;
      case 'session.close': this.closeSession(); break;
      case 'undo': this.undo(); break;
      case 'scroll': {
        const h = Math.max(1, this.viewH);
        const by = { halfDown: -(h >> 1), halfUp: h >> 1, pageDown: -h, pageUp: h, lineDown: -1, lineUp: 1 }[a.by] || 0;
        s.scroll = Math.max(0, s.scroll + by);
        break;
      }
      case 'scroll.top': s.scroll = Number.MAX_SAFE_INTEGER; break;
      case 'scroll.bottom': s.scroll = 0; break;
      case 'interrupt':
        if (s.interrupt()) { this.flash(this.say('interrupted'), 'warn'); this.updateSpinner(); }
        else this.flash(this.say('nothingRunning'));
        break;
      case 'quit': {
        const busy = this.sessions.filter((x) => x.status === 'busy').length;
        debug('quit requested', { busy, force: a.force, statuses: this.sessions.map((x) => [x.status, !!x.turn, x.queue.length]) });
        if (busy && !a.force) this.flash(this.say('quitBlocked', busy), 'warn');
        else this.quit();
        break;
      }
      case 'command': this.command(a.text); break;
      case 'redraw': if (a.full) this.screen.invalidate(); break;
    }
  }

  resolveDir(arg) {
    const p = arg.replace(/^~(?=$|\/)/, os.homedir());
    return path.resolve(this.cur().cwd, p);
  }

  command(text) {
    if (!text) return;
    const [cmd, ...rest] = text.split(/\s+/);
    const arg = rest.join(' ');
    const s = this.cur();
    switch (cmd) {
      case 'q': case 'quit': case 'qa': case 'qall': case 'wq': case 'x': case 'xa': case 'wqa':
        return this.dispatch({ type: 'quit' });
      case 'q!': case 'qa!': case 'quit!':
        return this.dispatch({ type: 'quit', force: true });
      case 'e': case 'edit': case 'new': case 'enew': case 'tabnew': {
        const dir = arg ? this.resolveDir(arg) : s.cwd;
        let ok = false;
        try { ok = fs.statSync(dir).isDirectory(); } catch {}
        if (!ok) return this.flash(`not a directory: ${dir}`, 'err');
        this.newSession(dir);
        return this.flash(`new session in ${dir}`);
      }
      case 'bd': case 'bdelete': case 'close': return this.closeSession();
      case 'bn': case 'bnext': case 'tabn': case 'tabnext': return this.dispatch({ type: 'session.next' });
      case 'bp': case 'bprev': case 'bprevious': case 'tabp': case 'tabprev': return this.dispatch({ type: 'session.prev' });
      case 'b': case 'buffer': return this.switchTo(Number(arg) - 1);
      case 'rename': case 'name': case 'file':
        if (!arg) return this.flash(`name: ${s.name}`);
        s.name = arg;
        this.persist();
        return;
      case 'resume': {
        if (!/^[0-9a-f-]{36}$/i.test(arg)) return this.flash('usage: :resume <session-uuid>', 'err');
        const n = this.addSession({ cwd: s.cwd, agentId: arg, started: true }, this.active + 1);
        this.switchTo(this.sessions.indexOf(n));
        return;
      }
      case 'ls': case 'buffers': case 'sessions':
        return s.info(this.sessions.map((x, i) => `${i === this.active ? '>' : ' '} ${i + 1} ${x.name}  ${x.cwd}  ${x.status}${x.agentId ? '  ' + x.agentId : ''}`).join('\n'));
      case 'help': case 'h': return s.info(HELP);
      case 'persona': {
        const id = arg.toLowerCase();
        if (!arg) return this.flash(`persona: ${this.persona?.id || 'off'} · options: ${Object.keys(PERSONAS).join(', ')}, off`);
        if (id !== 'off' && !PERSONAS[id]) return this.flash(`unknown persona: ${arg}`, 'err');
        this.applyPersona(id === 'off' ? null : id);
        this.persist();
        return this.flash(this.say('persona'), 'info', 4000);
      }
    }
    if (/^\d+$/.test(cmd)) return this.switchTo(Number(cmd) - 1);
    this.flash(this.say('unknown', cmd), 'err');
  }

  // ---- rendering ------------------------------------------------------------

  invalidate() {
    if (this.renderTimer || this.quitting) return;
    this.renderTimer = setTimeout(() => { this.renderTimer = null; this.renderNow(); }, 16);
  }

  renderNow() {
    if (this.quitting) return;
    if (this.renderTimer) { clearTimeout(this.renderTimer); this.renderTimer = null; }
    const { lines, cursor, viewH } = renderFrame(this, this.screen.cols, this.screen.rows);
    this.viewH = viewH;
    this.screen.draw(lines, cursor);
  }
}
