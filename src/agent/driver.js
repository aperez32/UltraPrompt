// PersistentDriver: one long-lived harness process, many turns over stdin,
// newline-delimited JSON on stdout. Events are buffered until a listener
// attaches, so a pre-warmed process can be handed off without losing anything.

import { spawn } from 'node:child_process';
import { EventEmitter } from 'node:events';

const STDERR_TAIL = 4096;

export class PersistentDriver extends EventEmitter {
  constructor(adapter, { cwd, sessionId, resume = false, model, mode = 'edits', appendSystemPrompt, gen = 0, spawnFn = spawn }) {
    super();
    this.adapter = adapter;
    this.cwd = cwd;
    this.sessionId = sessionId;
    this.resume = resume;
    this.model = model;
    this.mode = mode;
    this.appendSystemPrompt = appendSystemPrompt;
    this.gen = gen; // agent-options generation this process was spawned with
    this.spawnFn = spawnFn;
    this.child = null;
    this.alive = false;
    this.ready = false;
    this.stderr = '';
    this.buffer = [];
    this.listener = null;
    this.state = adapter.newParseState();
    this.state.cwd = cwd;
  }

  attach(fn) {
    this.listener = fn;
    const b = this.buffer;
    this.buffer = [];
    for (const ev of b) fn(ev);
  }

  emitEvent(ev) {
    if (this.listener) this.listener(ev);
    else this.buffer.push(ev);
  }

  start() {
    const argv = this.adapter.argv({
      sessionId: this.sessionId, resume: this.resume, model: this.model, mode: this.mode,
      appendSystemPrompt: this.appendSystemPrompt,
    });
    let child;
    try {
      child = this.spawnFn(this.adapter.bin, argv, { cwd: this.cwd, env: process.env, stdio: ['pipe', 'pipe', 'pipe'] });
    } catch (err) {
      queueMicrotask(() => this.emitEvent({ type: 'exit', code: -1, stderr: String(err.message || err) }));
      return this;
    }
    this.child = child;
    this.alive = true;
    let buf = '';
    child.stdout.setEncoding('utf8');
    child.stdout.on('data', (d) => {
      buf += d;
      let i;
      while ((i = buf.indexOf('\n')) >= 0) {
        const line = buf.slice(0, i);
        buf = buf.slice(i + 1);
        if (!line.trim()) continue;
        let obj;
        try { obj = JSON.parse(line); } catch { continue; }
        for (const ev of this.adapter.parse(obj, this.state)) {
          if (ev.type === 'ready') this.ready = true;
          this.emitEvent(ev);
        }
      }
    });
    child.stderr.setEncoding('utf8');
    child.stderr.on('data', (d) => {
      this.stderr = (this.stderr + d).slice(-STDERR_TAIL);
    });
    child.stdin.on('error', () => {});
    let exited = false;
    const onExit = (code, err) => {
      if (exited) return;
      exited = true;
      this.alive = false;
      this.emitEvent({ type: 'exit', code, stderr: err ? String(err.message || err) : this.stderr.trim() });
    };
    child.on('error', (err) => onExit(-1, err));
    child.on('exit', (code, signal) => onExit(code ?? (signal ? 128 : -1)));
    return this;
  }

  send(text) {
    if (!this.alive) return false;
    this.child.stdin.write(this.adapter.encode(text));
    return true;
  }

  kill() {
    if (!this.child || !this.alive) return;
    const c = this.child;
    try { c.kill('SIGTERM'); } catch {}
    const t = setTimeout(() => { try { c.kill('SIGKILL'); } catch {} }, 2000);
    t.unref();
  }
}
