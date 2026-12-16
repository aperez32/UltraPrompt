// ~/.ultraprompt/state.json. Debounced atomic writes, never on the hot path.

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

export const HOME = process.env.ULTRAPROMPT_HOME || path.join(os.homedir(), '.ultraprompt');
const FILE = path.join(HOME, 'state.json');

export function loadState() {
  try { return JSON.parse(fs.readFileSync(FILE, 'utf8')); } catch { return null; }
}

function write(obj, sync) {
  const tmp = FILE + '.' + process.pid + '.tmp';
  const data = JSON.stringify(obj, null, 2);
  if (sync) {
    fs.mkdirSync(HOME, { recursive: true });
    fs.writeFileSync(tmp, data);
    fs.renameSync(tmp, FILE);
    return;
  }
  fs.promises.mkdir(HOME, { recursive: true })
    .then(() => fs.promises.writeFile(tmp, data))
    .then(() => fs.promises.rename(tmp, FILE))
    .catch(() => {});
}

let timer = null;
let latest = null;
export function saveState(obj) {
  latest = obj;
  if (timer) return;
  timer = setTimeout(() => { timer = null; write(latest, false); }, 300);
  timer.unref?.();
}

export function saveStateNow(obj) {
  clearTimeout(timer);
  timer = null;
  try { write(obj, true); } catch {}
}
