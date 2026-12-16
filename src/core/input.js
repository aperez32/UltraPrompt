// Raw terminal bytes -> key events. Handles legacy sequences, the kitty keyboard
// protocol (so Esc is instant, no vim-style timeout), and bracketed paste.
//
// Key shape: { name, ch?, ctrl?, alt?, shift? }
//   printable:  { name: 'a', ch: 'a' }
//   specials:   enter escape backspace delete tab up down left right home end
//               pageup pagedown newline
//   paste:      { name: 'paste', text }

const PASTE_START = '\x1b[200~';
const PASTE_END = '\x1b[201~';

function single(c) {
  switch (c) {
    case '\r': return { name: 'enter' };
    case '\n': return { name: 'newline' }; // Ctrl-J
    case '\t': return { name: 'tab' };
    case '\x7f': case '\b': return { name: 'backspace' };
    case '\x1e': return { name: '^', ctrl: true }; // Ctrl-^
    case '\x1b': return { name: 'escape' };
  }
  const code = c.codePointAt(0);
  if (code >= 1 && code <= 26) return { name: String.fromCharCode(code + 96), ctrl: true };
  if (code < 32) return { name: 'unknown' };
  return { name: c, ch: c };
}

function mods(n) {
  const m = (parseInt(n, 10) || 1) - 1;
  return { shift: !!(m & 1), alt: !!(m & 2), ctrl: !!(m & 4) };
}

const TILDE = { 1: 'home', 7: 'home', 4: 'end', 8: 'end', 2: 'insert', 3: 'delete', 5: 'pageup', 6: 'pagedown' };
const LETTER = { A: 'up', B: 'down', C: 'right', D: 'left', H: 'home', F: 'end' };
const KITTY = { 27: 'escape', 13: 'enter', 9: 'tab', 127: 'backspace', 8: 'backspace' };

export function decodeCSI(params, final) {
  const parts = params.split(';');
  if (final === '~') {
    const n = parseInt(parts[0], 10);
    if (n === 200) return { name: 'paste-start' };
    if (n === 201) return null;
    return TILDE[n] ? { name: TILDE[n], ...mods(parts[1]) } : { name: 'unknown' };
  }
  if (LETTER[final]) return { name: LETTER[final], ...mods(parts[1]) };
  if (final === 'Z') return { name: 'tab', shift: true };
  if (final === 'u') {
    const code = parseInt(parts[0].split(':')[0], 10);
    const m = mods((parts[1] || '1').split(':')[0]);
    if (KITTY[code]) return { name: KITTY[code], ...m };
    if (!Number.isFinite(code) || code < 32 || code > 0x10ffff || (code >= 57344 && code <= 63743)) {
      return { name: 'unknown' };
    }
    const c = String.fromCodePoint(code);
    if (!m.ctrl && !m.alt) {
      const ch = m.shift ? c.toUpperCase() : c;
      return { name: ch, ch };
    }
    return { name: c.toLowerCase(), ...m };
  }
  return { name: 'unknown' };
}

export class KeyDecoder {
  constructor(emit) {
    this.emit = emit;
    this.pending = '';
    this.paste = null;
    this.timer = null;
  }

  feed(chunk) {
    clearTimeout(this.timer);
    let s = this.pending + chunk;
    this.pending = '';
    const keys = [];
    let i = 0;
    while (i < s.length) {
      if (this.paste !== null) {
        this.paste += s.slice(i);
        const end = this.paste.indexOf(PASTE_END);
        if (end < 0) { i = s.length; break; }
        keys.push({ name: 'paste', text: this.paste.slice(0, end) });
        s = this.paste.slice(end + PASTE_END.length);
        this.paste = null;
        i = 0;
        continue;
      }
      const c = s[i];
      if (c !== '\x1b') {
        const cp = s.codePointAt(i);
        const ch = String.fromCodePoint(cp);
        i += ch.length;
        keys.push(single(ch));
        continue;
      }
      // ESC. A lone ESC at the end of a read is the Escape key: terminals send
      // whole sequences in a single write, so no timeout is needed.
      if (i + 1 >= s.length) { keys.push({ name: 'escape' }); i++; continue; }
      const nx = s[i + 1];
      if (nx === '[') {
        let j = i + 2;
        while (j < s.length && !(s.charCodeAt(j) >= 0x40 && s.charCodeAt(j) <= 0x7e)) j++;
        if (j >= s.length) { this.pending = s.slice(i); break; }
        const seq = s.slice(i, j + 1);
        i = j + 1;
        if (seq === PASTE_START) { this.paste = ''; continue; }
        const k = decodeCSI(s.slice(i - seq.length + 2, i - 1), s[i - 1]);
        if (k) keys.push(k);
        continue;
      }
      if (nx === 'O') {
        if (i + 2 >= s.length) { this.pending = s.slice(i); break; }
        const f = s[i + 2];
        i += 3;
        keys.push(LETTER[f] ? { name: LETTER[f] } : { name: 'unknown' });
        continue;
      }
      if (nx === '\x1b') { keys.push({ name: 'escape' }); i++; continue; }
      // Alt + key
      const cp = s.codePointAt(i + 1);
      const ch = String.fromCodePoint(cp);
      i += 1 + ch.length;
      const k = single(ch);
      keys.push({ ...k, ch: undefined, alt: true });
    }
    if (this.pending) {
      // Incomplete sequence split across reads: give it a moment, then flush.
      this.timer = setTimeout(() => {
        const p = this.pending;
        this.pending = '';
        const out = [{ name: 'escape' }];
        for (const ch of p.slice(1)) out.push(single(ch));
        this.emit(out);
      }, 25);
    }
    if (keys.length) this.emit(keys);
  }
}
