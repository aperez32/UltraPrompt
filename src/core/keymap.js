// Vim-style modal keymap. Pure: keys in, actions out. No side effects.
//
// Modes: normal | insert | command
// Chords (gt, gT, gg, dd, ZZ, ZQ) get a generous "coyote time" window so a
// slightly slow second key still lands.

export const CHORD_MS = 600;

const CHORDS = {
  gt: { type: 'session.next' },
  gT: { type: 'session.prev' },
  gg: { type: 'scroll.top' },
  dd: { type: 'session.close' },
  ZZ: { type: 'quit' },
  ZQ: { type: 'quit', force: true },
};
const CHORD_PREFIX = new Set(['g', 'd', 'Z']);

export class Keymap {
  constructor({ now = () => Date.now(), chordMs = CHORD_MS } = {}) {
    this.mode = 'normal';
    this.pending = null;
    this.pendingAt = 0;
    this.cmd = '';
    this.now = now;
    this.chordMs = chordMs;
  }

  setMode(mode) {
    this.mode = mode;
    this.pending = null;
    if (mode === 'command') this.cmd = '';
    return { type: 'mode', mode };
  }

  handle(k) {
    if (this.mode === 'insert') return this.insert(k);
    if (this.mode === 'command') return this.command(k);
    return this.normal(k);
  }

  insert(k) {
    if (k.name === 'escape' || (k.ctrl && (k.name === 'c' || k.name === '['))) return [this.setMode('normal')];
    if (k.name === 'enter' && !k.shift && !k.alt) return [{ type: 'submit' }];
    return [{ type: 'edit', key: k }];
  }

  command(k) {
    if (k.name === 'escape' || (k.ctrl && k.name === 'c')) return [this.setMode('normal')];
    if (k.name === 'enter') {
      const text = this.cmd.trim();
      return [this.setMode('normal'), { type: 'command', text }];
    }
    if (k.name === 'backspace') {
      if (!this.cmd) return [this.setMode('normal')];
      this.cmd = [...this.cmd].slice(0, -1).join('');
      return [{ type: 'redraw' }];
    }
    if (k.ctrl && k.name === 'u') { this.cmd = ''; return [{ type: 'redraw' }]; }
    if (k.name === 'paste') { this.cmd += k.text.replace(/\s+/g, ' '); return [{ type: 'redraw' }]; }
    if (k.ch && !k.ctrl && !k.alt) { this.cmd += k.ch; return [{ type: 'redraw' }]; }
    return [];
  }

  normal(k) {
    const name = k.ctrl || k.alt ? null : k.ch;
    if (this.pending) {
      const fresh = this.now() - this.pendingAt <= this.chordMs;
      const chord = this.pending + (name || '');
      this.pending = null;
      if (fresh && CHORDS[chord]) return [CHORDS[chord]];
      // Not a chord: fall through and treat this key on its own.
    }
    if (k.ctrl) {
      switch (k.name) {
        case 'd': return [{ type: 'scroll', by: 'halfDown' }];
        case 'u': return [{ type: 'scroll', by: 'halfUp' }];
        case 'f': return [{ type: 'scroll', by: 'pageDown' }];
        case 'b': return [{ type: 'scroll', by: 'pageUp' }];
        case 'e': return [{ type: 'scroll', by: 'lineDown' }];
        case 'y': return [{ type: 'scroll', by: 'lineUp' }];
        case 'c': return [{ type: 'interrupt' }];
        case 'l': return [{ type: 'redraw', full: true }];
        case '^': case '6': return [{ type: 'session.alternate' }];
      }
      return [];
    }
    switch (k.name) {
      case 'down': return [{ type: 'session.next' }];
      case 'up': return [{ type: 'session.prev' }];
      case 'tab': return [{ type: k.shift ? 'session.prev' : 'session.alternate' }];
      case 'pageup': return [{ type: 'scroll', by: 'pageUp' }];
      case 'pagedown': return [{ type: 'scroll', by: 'pageDown' }];
      case 'enter': return [this.setMode('insert')];
      case 'paste': return [this.setMode('insert'), { type: 'edit', key: k }];
    }
    if (!name) return [];
    if (CHORD_PREFIX.has(name)) {
      this.pending = name;
      this.pendingAt = this.now();
      return [{ type: 'redraw' }];
    }
    switch (name) {
      case 'i': case 'a': case 'I': case 'A': return [this.setMode('insert')];
      case 'o': case 'O': return [{ type: 'session.new' }, this.setMode('insert')];
      case ':': return [this.setMode('command')];
      case 'j': return [{ type: 'session.next' }];
      case 'k': return [{ type: 'session.prev' }];
      case 'G': return [{ type: 'scroll.bottom' }];
      case 'u': return [{ type: 'undo' }];
    }
    if (name >= '1' && name <= '9') return [{ type: 'session.goto', index: Number(name) - 1 }];
    return [];
  }
}
