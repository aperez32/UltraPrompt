// Line counting for agent edits.

export function countLines(s) {
  if (!s) return 0;
  const n = s.split('\n').length;
  return s.endsWith('\n') ? n - 1 : n;
}

export function countPatch(hunks) {
  let added = 0, removed = 0;
  for (const h of hunks || []) {
    for (const l of h.lines || []) {
      if (l[0] === '+') added++;
      else if (l[0] === '-') removed++;
    }
  }
  return { added, removed };
}

// Naive line diff for when no patch is available: trim the common prefix and
// suffix lines and count what's left on each side.
export function countReplace(oldS = '', newS = '') {
  const a = oldS.split('\n'), b = newS.split('\n');
  let s = 0;
  while (s < a.length && s < b.length && a[s] === b[s]) s++;
  let e = 0;
  while (e < a.length - s && e < b.length - s && a[a.length - 1 - e] === b[b.length - 1 - e]) e++;
  return { added: b.length - s - e, removed: a.length - s - e };
}

export function add(a, b) {
  return { added: (a?.added || 0) + (b?.added || 0), removed: (a?.removed || 0) + (b?.removed || 0) };
}
