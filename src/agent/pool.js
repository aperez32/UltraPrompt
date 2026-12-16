// Warm pool: keep one pre-spawned harness process idle so a brand-new session
// skips process startup (config load, MCP connect, hooks) on its first prompt.

import { randomUUID } from 'node:crypto';
import { PersistentDriver } from './driver.js';

export class WarmPool {
  // agentOpts: shared { model, appendSystemPrompt, gen }. Bumping gen makes
  // existing processes stale.
  constructor({ adapter, cwd, agentOpts, enabled = true, spawnFn }) {
    this.adapter = adapter;
    this.cwd = cwd;
    this.agentOpts = agentOpts;
    this.enabled = enabled && adapter.driver === 'persistent';
    this.spawnFn = spawnFn;
    this.driver = null;
    this.failures = 0;
  }

  fill() {
    if (!this.enabled || this.driver || this.failures >= 3) return;
    const d = new PersistentDriver(this.adapter, {
      ...this.agentOpts, cwd: this.cwd, sessionId: randomUUID(), resume: false, spawnFn: this.spawnFn,
    });
    // An idle process dying on its own is a failure; stop retrying after a few.
    // Other events (e.g. `ready`) stay buffered for whoever claims the driver.
    d.attach((ev) => {
      if (ev.type === 'exit' && this.driver === d) { this.driver = null; this.failures++; }
      else d.buffer.push(ev);
    });
    d.start();
    this.driver = d;
  }

  // Hand over the warm process if it matches; refill in the background.
  claim(cwd) {
    const d = this.driver;
    if (d && d.gen !== this.agentOpts.gen) { this.reset(); return null; }
    if (!d || !d.alive || d.cwd !== cwd) return null;
    this.driver = null;
    d.listener = null;
    setTimeout(() => this.fill(), 250).unref?.();
    return d;
  }

  retarget(cwd) {
    if (cwd === this.cwd) return;
    this.cwd = cwd;
    if (this.driver) { this.driver.kill(); this.driver = null; }
    this.fill();
  }

  // Options changed: replace the warm process.
  reset() {
    if (this.driver) { this.driver.kill(); this.driver = null; }
    this.failures = 0;
    this.fill();
  }

  dispose() {
    this.enabled = false;
    if (this.driver) { this.driver.kill(); this.driver = null; }
  }
}
