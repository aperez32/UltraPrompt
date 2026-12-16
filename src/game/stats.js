// Run telemetry: prompts/sec, diff size over time, spend. Pure + cheap.

const SPARK = '▁▂▃▄▅▆▇█';

export class Stats {
  constructor(now = Date.now()) {
    this.start = now;
    this.prompts = []; // send timestamps
    this.turns = []; // { t, added, removed, ms }
    this.added = 0;
    this.removed = 0;
    this.cost = 0;
  }

  onPrompt(t = Date.now()) { this.prompts.push(t); }

  onTurn({ diff, ms }, t = Date.now()) {
    const added = diff?.added || 0, removed = diff?.removed || 0;
    this.turns.push({ t, added, removed, ms });
    this.added += added;
    this.removed += removed;
  }

  onCost(usd) { this.cost += usd || 0; }

  pps(now = Date.now()) {
    return this.prompts.length / Math.max(1, (now - this.start) / 1000);
  }

  // prompts/sec over the trailing window
  ppsWindow(now = Date.now(), windowMs = 60_000) {
    let n = 0;
    for (let i = this.prompts.length - 1; i >= 0 && now - this.prompts[i] <= windowMs; i--) n++;
    return n / (windowMs / 1000);
  }

  avgDiff() {
    if (!this.turns.length) return 0;
    return (this.added + this.removed) / this.turns.length;
  }

  sparkline(width) {
    const xs = this.turns.slice(-width).map((t) => t.added + t.removed);
    if (!xs.length) return '';
    const max = Math.max(...xs, 1);
    return xs.map((x) => (x === 0 ? '·' : SPARK[Math.min(7, Math.floor((x / max) * 7.999))])).join('');
  }
}
