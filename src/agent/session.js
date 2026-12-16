// A session = one agent conversation: transcript, prompt queue, draft, and the
// (possibly dead) driver process behind it. Harness-agnostic: it only consumes
// protocol events.
//
// Transcript entries:
//   { kind: 'user', text }            { kind: 'text', text }   (assistant)
//   { kind: 'tool', id, name, toolKind, summary, status: run|ok|err, diff?, error? }
//   { kind: 'info', text }            { kind: 'error', text }
//   { kind: 'turn', ok, ms, diff, cost }
// Every entry carries `v` (bumped on mutation) for the renderer's wrap cache.

import { EventEmitter } from 'node:events';
import { randomUUID } from 'node:crypto';
import path from 'node:path';
import { PersistentDriver } from './driver.js';
import { Editor } from '../core/editor.js';
import { add } from '../game/diff.js';

export class Session extends EventEmitter {
  constructor({ adapter, pool, name, cwd, agentId = null, started = false, agentOpts = { gen: 0 }, createdAt }) {
    super();
    this.adapter = adapter;
    this.pool = pool;
    this.cwd = cwd;
    this.name = name || path.basename(cwd) || cwd;
    this.agentId = agentId;
    this.started = started;
    this.agentOpts = agentOpts; // shared { model, appendSystemPrompt, gen }
    this.modelName = null;
    this.createdAt = createdAt || Date.now();
    this.entries = [];
    this.status = 'idle';
    this.queue = [];
    this.editor = new Editor();
    this.scroll = 0;
    this.unread = false;
    this.driver = null;
    this.turn = null;
    this.tools = new Map();
    this.historyLoaded = !started;
    this.retried = false;
  }

  push(entry) {
    entry.v = 0;
    this.entries.push(entry);
    return entry;
  }

  info(text) { this.push({ kind: 'info', text }); this.emit('change'); }

  ensureDriver() {
    if (this.driver && this.driver.alive) {
      if (this.driver.gen === this.agentOpts.gen || this.status === 'busy') return this.driver;
      // Spawned with old options (e.g. persona changed): replace it.
      this.driver.kill();
      this.driver = null;
    }
    let d = !this.started && this.pool ? this.pool.claim(this.cwd) : null;
    if (d) {
      this.agentId = d.sessionId;
    } else {
      if (!this.agentId) this.agentId = randomUUID();
      d = new PersistentDriver(this.adapter, {
        ...this.agentOpts, cwd: this.cwd, sessionId: this.agentId, resume: this.started,
      }).start();
    }
    this.driver = d;
    d.attach((ev) => this.onEvent(ev, d));
    this.emit('persist');
    return d;
  }

  submit(text) {
    if (this.status === 'busy') {
      this.queue.push(text);
      this.emit('change');
      return 'queued';
    }
    this.run(text);
    return 'sent';
  }

  run(text) {
    const d = this.ensureDriver();
    const userEntry = this.push({ kind: 'user', text });
    this.status = 'busy';
    this.turn = { start: Date.now(), diff: { added: 0, removed: 0 }, text: null, cost: 0, prompt: text, userEntry };
    this.started = true;
    this.emit('agent', { type: 'turn.start' });
    this.emit('persist');
    d.send(text);
    this.emit('change');
  }

  onEvent(ev, d) {
    if (d !== this.driver) return; // stale (killed) process
    const t = this.turn;
    switch (ev.type) {
      case 'ready':
        if (ev.sessionId && ev.sessionId !== this.agentId) { this.agentId = ev.sessionId; this.emit('persist'); }
        if (ev.model) this.modelName = ev.model;
        break;
      case 'text.delta': {
        if (!t) break;
        if (!t.text) t.text = this.push({ kind: 'text', text: '' });
        t.text.text += ev.text;
        t.text.v++;
        break;
      }
      case 'tool.start': {
        if (t) t.text = null;
        const e = this.push({ kind: 'tool', id: ev.id, name: ev.name, toolKind: ev.kind, summary: ev.summary, status: 'run' });
        this.tools.set(ev.id, e);
        break;
      }
      case 'tool.end': {
        const e = this.tools.get(ev.id);
        this.tools.delete(ev.id);
        if (e) {
          e.status = ev.ok ? 'ok' : 'err';
          if (ev.diff) e.diff = ev.diff;
          if (ev.error) e.error = ev.error;
          e.v++;
        }
        if (t && ev.diff) t.diff = add(t.diff, ev.diff);
        break;
      }
      case 'denied':
        this.push({ kind: 'error', text: `denied ${ev.tool}${ev.summary ? ': ' + ev.summary : ''} (edits-only mode)` });
        break;
      case 'usage':
        if (t) t.cost += ev.costUsd || 0;
        break;
      case 'turn.end':
        if (!ev.ok && ev.error) this.push({ kind: 'error', text: ev.error });
        this.finish(ev.ok, ev.durationMs);
        break;
      case 'exit':
        this.driver = null;
        for (const e of this.tools.values()) { e.status = 'err'; e.v++; }
        this.tools.clear();
        if (!d.ready && d.resume && /no conversation found/i.test(ev.stderr || '') && !this.retried) {
          // The agent's log is gone: start a fresh conversation and replay.
          this.retried = true;
          this.started = false;
          this.agentId = null;
          const prompt = t?.prompt;
          this.push({ kind: 'info', text: 'session log not found, starting a fresh conversation' });
          if (prompt) {
            this.status = 'idle';
            this.turn = null;
            this.entries = this.entries.filter((e) => e !== t.text && e !== t.userEntry);
            this.run(prompt);
            return;
          }
        }
        if (this.status === 'busy') {
          const why = ev.stderr ? ev.stderr.split('\n').slice(-3).join(' ').slice(0, 400) : '';
          this.push({ kind: 'error', text: `agent process exited (code ${ev.code})${why ? ': ' + why : ''}` });
          this.finish(false);
        }
        break;
    }
    this.emit('agent', ev);
    this.emit('change');
  }

  finish(ok, durationMs) {
    const t = this.turn;
    if (!t) return;
    this.turn = null;
    this.status = 'idle';
    const ms = durationMs || Date.now() - t.start;
    this.push({ kind: 'turn', ok, ms, diff: t.diff, cost: t.cost });
    this.emit('agent', { type: 'turn.done', ok, ms, diff: t.diff, cost: t.cost });
    if (this.queue.length) this.run(this.queue.shift());
  }

  interrupt() {
    if (this.status !== 'busy') return false;
    const d = this.driver;
    this.driver = null;
    if (d) d.kill();
    for (const e of this.tools.values()) { e.status = 'err'; e.v++; }
    this.tools.clear();
    const dropped = this.queue.length;
    this.queue = [];
    this.push({ kind: 'info', text: `interrupted${dropped ? ` (dropped ${dropped} queued)` : ''}` });
    this.finish(false);
    return true;
  }

  // Pull back the most recently queued prompt (undo grace).
  unqueue() {
    const text = this.queue.pop();
    if (text !== undefined) this.emit('change');
    return text;
  }

  close() {
    if (this.driver) this.driver.kill();
    this.driver = null;
    this.status = 'idle';
    this.turn = null;
  }

  async loadHistory() {
    if (this.historyLoaded || !this.agentId || !this.adapter.loadHistory) return;
    this.historyLoaded = true;
    try {
      const hist = await this.adapter.loadHistory({ sessionId: this.agentId, cwd: this.cwd });
      if (!hist || !hist.length) return;
      for (const e of hist) e.v = 0;
      this.entries = [...hist, { kind: 'info', text: `restored ${hist.length} entries from session log`, v: 0 }, ...this.entries];
      this.emit('change');
    } catch {}
  }

  toJSON() {
    return {
      adapter: this.adapter.id, name: this.name, cwd: this.cwd,
      agentId: this.agentId, started: this.started, createdAt: this.createdAt,
    };
  }
}
