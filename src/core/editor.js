// Multi-line prompt editor. Pure state; the renderer asks it for a wrapped
// layout and the visual cursor position.

import { charWidth } from '../render/text.js';

const isWordChar = (c) => /[\p{L}\p{N}_]/u.test(c);

export class Editor {
  constructor() {
    this.text = '';
    this.cur = 0; // UTF-16 index
    this.histIdx = -1;
    this.stash = '';
  }

  set(text) { this.text = text; this.cur = text.length; }
  clear() { this.set(''); this.histIdx = -1; }

  insert(s) {
    this.text = this.text.slice(0, this.cur) + s + this.text.slice(this.cur);
    this.cur += s.length;
  }

  prevIdx(i) {
    if (i <= 0) return 0;
    const c = this.text.charCodeAt(i - 1);
    return c >= 0xdc00 && c <= 0xdfff && i >= 2 ? i - 2 : i - 1;
  }
  nextIdx(i) {
    if (i >= this.text.length) return this.text.length;
    const c = this.text.charCodeAt(i);
    return c >= 0xd800 && c <= 0xdbff ? i + 2 : i + 1;
  }

  lineStart(i = this.cur) { return this.text.lastIndexOf('\n', i - 1) + 1; }
  lineEnd(i = this.cur) { const n = this.text.indexOf('\n', i); return n < 0 ? this.text.length : n; }

  backspace() {
    if (this.cur === 0) return;
    const p = this.prevIdx(this.cur);
    this.text = this.text.slice(0, p) + this.text.slice(this.cur);
    this.cur = p;
  }
  del() {
    if (this.cur >= this.text.length) return;
    this.text = this.text.slice(0, this.cur) + this.text.slice(this.nextIdx(this.cur));
  }
  deleteWord() {
    let i = this.cur;
    while (i > 0 && /\s/.test(this.text[i - 1])) i--;
    if (i > 0 && isWordChar(this.text[i - 1])) {
      while (i > 0 && isWordChar(this.text[i - 1])) i--;
    } else if (i > 0) i--;
    this.text = this.text.slice(0, i) + this.text.slice(this.cur);
    this.cur = i;
  }
  killToStart() {
    const s = this.lineStart();
    const from = s === this.cur && s > 0 ? s - 1 : s;
    this.text = this.text.slice(0, from) + this.text.slice(this.cur);
    this.cur = from;
  }
  killToEnd() {
    const e = this.lineEnd();
    const to = e === this.cur && e < this.text.length ? e + 1 : e;
    this.text = this.text.slice(0, this.cur) + this.text.slice(to);
  }

  // Vertical move inside multi-line text. Returns false at the top/bottom edge
  // (so the caller can fall through to history).
  vertical(dir) {
    const s = this.lineStart();
    const col = this.cur - s;
    if (dir < 0) {
      if (s === 0) return false;
      const ps = this.lineStart(s - 1);
      this.cur = Math.min(ps + col, s - 1);
    } else {
      const e = this.lineEnd();
      if (e >= this.text.length) return false;
      const ne = this.lineEnd(e + 1);
      this.cur = Math.min(e + 1 + col, ne);
    }
    return true;
  }

  history(dir, hist) {
    if (!hist.length) return;
    if (this.histIdx === -1) {
      if (dir > 0) return;
      this.stash = this.text;
      this.histIdx = hist.length;
    }
    const n = this.histIdx + dir;
    if (n < 0) return;
    if (n >= hist.length) { this.histIdx = -1; this.set(this.stash); return; }
    this.histIdx = n;
    this.set(hist[n]);
  }

  // Apply a key. Returns true if it was handled.
  key(k, hist = []) {
    if (k.name === 'paste') { this.insert(k.text.replace(/\r\n?/g, '\n')); return true; }
    if (k.ch && !k.ctrl && !k.alt) { this.insert(k.ch); return true; }
    if (k.ctrl) {
      switch (k.name) {
        case 'a': this.cur = this.lineStart(); return true;
        case 'e': this.cur = this.lineEnd(); return true;
        case 'w': this.deleteWord(); return true;
        case 'u': this.killToStart(); return true;
        case 'k': this.killToEnd(); return true;
        case 'b': this.cur = this.prevIdx(this.cur); return true;
        case 'f': this.cur = this.nextIdx(this.cur); return true;
        case 'h': this.backspace(); return true;
        case 'd': this.del(); return true;
        case 'p': if (!this.vertical(-1)) this.history(-1, hist); return true;
        case 'n': if (!this.vertical(1)) this.history(1, hist); return true;
      }
    }
    if (k.alt && k.name === 'backspace') { this.deleteWord(); return true; }
    switch (k.name) {
      case 'newline': this.insert('\n'); return true;
      case 'enter': if (k.shift || k.alt) { this.insert('\n'); return true; } return false;
      case 'backspace': this.backspace(); return true;
      case 'delete': this.del(); return true;
      case 'left': this.cur = this.prevIdx(this.cur); return true;
      case 'right': this.cur = this.nextIdx(this.cur); return true;
      case 'home': this.cur = this.lineStart(); return true;
      case 'end': this.cur = this.lineEnd(); return true;
      case 'up': if (!this.vertical(-1)) this.history(-1, hist); return true;
      case 'down': if (!this.vertical(1)) this.history(1, hist); return true;
    }
    return false;
  }

  // Hard-wrap to `width` cells. Returns { lines, row, col } where row/col is the
  // cursor's visual position.
  layout(width) {
    const lines = [];
    let line = '', col = 0, row = 0, cr = 0, cc = 0;
    const w = Math.max(1, width);
    let i = 0;
    for (const ch of this.text) {
      const cw = ch === '\n' ? 0 : charWidth(ch.codePointAt(0));
      if (ch !== '\n' && col + cw > w) { lines.push(line); line = ''; col = 0; row++; }
      if (i === this.cur) { cr = row; cc = col; }
      if (ch === '\n') {
        lines.push(line); line = ''; col = 0; row++;
      } else {
        line += ch; col += cw;
      }
      i += ch.length;
    }
    if (this.cur >= this.text.length) {
      if (col >= w) { lines.push(line); line = ''; col = 0; row++; }
      cr = row; cc = col;
    }
    lines.push(line);
    return { lines, row: cr, col: cc };
  }
}
