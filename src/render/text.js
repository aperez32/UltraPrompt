// Display-width-aware text helpers. Everything the renderer draws goes through
// here so that every row is exactly `cols` cells wide.

const WIDE = [
  [0x1100, 0x115f], [0x231a, 0x231b], [0x2329, 0x232a], [0x23e9, 0x23ec], [0x23f0, 0x23f0],
  [0x23f3, 0x23f3], [0x25fd, 0x25fe], [0x2614, 0x2615], [0x2648, 0x2653], [0x267f, 0x267f],
  [0x2693, 0x2693], [0x26a1, 0x26a1], [0x26aa, 0x26ab], [0x26bd, 0x26be], [0x26c4, 0x26c5],
  [0x26ce, 0x26ce], [0x26d4, 0x26d4], [0x26ea, 0x26ea], [0x26f2, 0x26f3], [0x26f5, 0x26f5],
  [0x26fa, 0x26fa], [0x26fd, 0x26fd], [0x2705, 0x2705], [0x270a, 0x270b], [0x2728, 0x2728],
  [0x274c, 0x274c], [0x274e, 0x274e], [0x2753, 0x2755], [0x2757, 0x2757], [0x2795, 0x2797],
  [0x27b0, 0x27b0], [0x27bf, 0x27bf], [0x2b1b, 0x2b1c], [0x2b50, 0x2b50], [0x2b55, 0x2b55],
  [0x2e80, 0x303e], [0x3041, 0x33ff], [0x3400, 0x4dbf], [0x4e00, 0x9fff], [0xa000, 0xa4cf],
  [0xa960, 0xa97f], [0xac00, 0xd7a3], [0xf900, 0xfaff], [0xfe10, 0xfe19], [0xfe30, 0xfe6f],
  [0xff00, 0xff60], [0xffe0, 0xffe6], [0x1f004, 0x1f004], [0x1f0cf, 0x1f0cf], [0x1f18e, 0x1f18e],
  [0x1f191, 0x1f19a], [0x1f200, 0x1f251], [0x1f300, 0x1f64f], [0x1f680, 0x1f6ff],
  [0x1f7e0, 0x1f7eb], [0x1f90c, 0x1f9ff], [0x1fa70, 0x1faff], [0x20000, 0x3fffd],
];

const ZERO = [
  [0x0300, 0x036f], [0x0483, 0x0489], [0x0591, 0x05bd], [0x0610, 0x061a], [0x064b, 0x065f],
  [0x1ab0, 0x1aff], [0x1dc0, 0x1dff], [0x200b, 0x200f], [0x2028, 0x202e], [0x2060, 0x2064],
  [0x20d0, 0x20ff], [0xfe00, 0xfe0f], [0xfe20, 0xfe2f], [0xfeff, 0xfeff], [0xe0100, 0xe01ef],
];

function inRanges(cp, ranges) {
  let lo = 0, hi = ranges.length - 1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    if (cp < ranges[mid][0]) hi = mid - 1;
    else if (cp > ranges[mid][1]) lo = mid + 1;
    else return true;
  }
  return false;
}

export function charWidth(cp) {
  if (cp < 0x20 || (cp >= 0x7f && cp < 0xa0)) return 0;
  if (cp < 0x300) return 1;
  if (inRanges(cp, ZERO)) return 0;
  if (inRanges(cp, WIDE)) return 2;
  return 1;
}

export function strWidth(s) {
  let w = 0;
  for (const ch of s) w += charWidth(ch.codePointAt(0));
  return w;
}

// Strip terminal escape sequences and control chars from untrusted text
// (agent output, tool output) so it can never move our cursor or restyle the UI.
export function sanitize(s) {
  return String(s)
    .replace(/\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)?/g, '')
    .replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, '')
    .replace(/\x1b./g, '')
    .replace(/\r\n?/g, '\n')
    .replace(/\t/g, '    ')
    .replace(/[\x00-\x09\x0b-\x1f\x7f]/g, '');
}

// Truncate to at most `width` cells.
export function truncate(s, width) {
  if (width <= 0) return '';
  let w = 0, out = '';
  for (const ch of s) {
    const cw = charWidth(ch.codePointAt(0));
    if (w + cw > width) break;
    out += ch;
    w += cw;
  }
  return out;
}

// Exactly `width` cells: truncated (with an ellipsis if `ellipsis`) or space-padded.
export function fit(s, width, ellipsis = false) {
  const sw = strWidth(s);
  if (sw <= width) return s + ' '.repeat(width - sw);
  if (ellipsis && width > 1) {
    const t = truncate(s, width - 1) + '…';
    return t + ' '.repeat(width - strWidth(t));
  }
  const t = truncate(s, width);
  return t + ' '.repeat(width - strWidth(t));
}

// Word-wrap plain text (no ANSI) to `width` cells. Returns an array of lines.
export function wrap(text, width) {
  if (width < 1) return [];
  const out = [];
  for (const line of String(text).split('\n')) {
    if (strWidth(line) <= width) { out.push(line); continue; }
    let cur = '', curW = 0, lastSpace = -1;
    for (const ch of line) {
      const cw = charWidth(ch.codePointAt(0));
      if (curW + cw > width) {
        if (ch === ' ') {
          out.push(cur.trimEnd());
          cur = ''; curW = 0; lastSpace = -1;
          continue;
        }
        if (lastSpace > 0) {
          out.push(cur.slice(0, lastSpace).trimEnd());
          cur = cur.slice(lastSpace + 1);
          curW = strWidth(cur);
          lastSpace = cur.lastIndexOf(' ');
        } else {
          out.push(cur);
          cur = ''; curW = 0;
          lastSpace = -1;
        }
      }
      if (ch === ' ') lastSpace = cur.length;
      cur += ch;
      curW += cw;
    }
    out.push(cur);
  }
  return out;
}
