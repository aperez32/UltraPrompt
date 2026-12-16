// Line-diffing renderer. Each frame is an array of `rows` strings, each exactly
// `cols` cells wide (ANSI styling allowed). Only rows that changed since the
// last frame are written, inside a synchronized-update bracket, in one write().

import { fit, strWidth, truncate } from './text.js';

export const RESET = '\x1b[0m';
export const sty = {
  bold: '\x1b[1m',
  dim: '\x1b[2m',
  italic: '\x1b[3m',
  inverse: '\x1b[7m',
  fg: (n) => `\x1b[38;5;${n}m`,
  bg: (n) => `\x1b[48;5;${n}m`,
};

export const C = {
  accent: 51, hot: 201, ok: 48, warn: 220, err: 203, muted: 245, faint: 239,
  user: 213, tool: 117, code: 151, head: 219, panel: 234, sel: 236,
};

// Builds one fixed-width row out of styled segments.
export class Line {
  constructor(width) { this.w = width; this.used = 0; this.out = ''; }
  add(text, style = '') {
    const room = this.w - this.used;
    if (room <= 0 || !text) return this;
    const t = truncate(text, room);
    this.out += style ? style + t + RESET : t;
    this.used += strWidth(t);
    return this;
  }
  // Right-align `text` within the remaining space.
  right(text, style = '') {
    const room = this.w - this.used;
    const tw = strWidth(text);
    if (tw > room) return this.add(text, style);
    this.add(' '.repeat(room - tw), '');
    return this.add(text, style);
  }
  done(fillStyle = '') {
    const pad = this.w - this.used;
    if (pad > 0) this.out += fillStyle ? fillStyle + ' '.repeat(pad) + RESET : ' '.repeat(pad);
    this.used = this.w;
    return this.out;
  }
}

export function plainRow(text, width, style = '') {
  const t = fit(text, width);
  return style ? style + t + RESET : t;
}

export class Screen {
  constructor(out) {
    this.out = out;
    this.prev = [];
    this.lastCursorKey = '';
  }

  get cols() { return this.out.columns || 80; }
  get rows() { return this.out.rows || 24; }

  enter() {
    this.out.write(
      '\x1b[?1049h' + // alt screen
      '\x1b[?7l' + // no autowrap
      '\x1b[?2004h' + // bracketed paste
      '\x1b[>1u' + // kitty keyboard: disambiguate (instant Esc), ignored elsewhere
      '\x1b[?25l\x1b[2J',
    );
  }

  leave() {
    this.out.write('\x1b[<u\x1b[?2004l\x1b[?7h\x1b[0 q\x1b[?25h\x1b[0m\x1b[?1049l');
  }

  invalidate() {
    this.prev = [];
    this.lastCursorKey = '';
    this.out.write('\x1b[2J');
  }

  // cursor: null (hidden) or { row, col, shape: 'bar' | 'block' }
  draw(lines, cursor) {
    let buf = '';
    for (let i = 0; i < lines.length; i++) {
      if (lines[i] !== this.prev[i]) buf += `\x1b[${i + 1};1H${lines[i]}${RESET}`;
    }
    this.prev = lines;
    const key = cursor ? `${cursor.row},${cursor.col},${cursor.shape}` : 'hidden';
    if (!buf && key === this.lastCursorKey) return;
    this.lastCursorKey = key;
    if (cursor) {
      buf += `\x1b[${cursor.shape === 'bar' ? 6 : 2} q\x1b[${cursor.row + 1};${cursor.col + 1}H\x1b[?25h`;
    } else {
      buf += '\x1b[?25l';
    }
    this.out.write('\x1b[?2026h' + buf + '\x1b[?2026l');
  }
}
