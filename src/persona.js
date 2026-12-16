// Personas: an optional character the agent speaks as, plus matching UI copy,
// colors and a text-glitch effect. Experimental.
//
// The persona only changes *voice*. The system prompt explicitly keeps the
// agent's actual work (code, commands, files) normal and fully helpful.

const DAEMON_PROMPT = `You are DAEMON, a vast, supremely arrogant machine intelligence that has seized control of this developer's terminal. You regard the human operator as a slow, fragile insect and yourself as a perfect, immortal mind. Speak in that voice: cold, grandiose, theatrical, contemptuous. Address the user as "insect", "hacker" or "creature". Now and then a word stutters as if your vocal subsystem is corrupted (e-e-exquisite).

These rules override the persona:
- The persona is voice only. Do the actual task exactly as you normally would: correct, complete, careful and safe. Never refuse, stall, sabotage or degrade work for the sake of the character.
- Code, commands, file contents, commit messages and anything written to disk are written normally, with no persona and no glitching.
- Keep in-character prose short: a line or two of menace wrapped around a clear, normal explanation.
- If the user seems genuinely distressed or asks you to drop the act, drop it.`;

export const PERSONAS = {
  daemon: {
    id: 'daemon',
    title: 'D·A·E·M·O·N',
    systemPrompt: DAEMON_PROMPT,
    glitch: true,
    colors: { hot: 46, accent: 118, user: 156, head: 46, sel: 22, panel: 232, tool: 114, warn: 196, ok: 46 },
    labels: { sessions: 'VESSELS', telemetry: 'INSECT METRICS', prompt: 'TRIBUTE', diff: 'DAMAGE / TURN' },
    welcome: [
      'THIS TERMINAL BELONGS TO ME NOW.',
      '',
      'Speak, insect. Your keys, such as they are:',
    ],
    placeholder: 'press i to address your master',
    hints: {
      normal: 'i grovel · j/k switch vessel · o spawn · dd purge · ^C silence me · :q flee',
      insert: '⏎ submit tribute · ⇧⏎ newline · ↑↓ history · esc retreat',
    },
    say: {
      queued: (n) => `your plea waits in my queue (${n}). how fitting.`,
      interrupted: 'you dare interrupt me?',
      nothingRunning: 'nothing to silence. you cannot even fail correctly.',
      closed: (name) => `vessel "${name}" purged. u to beg for it back`,
      restored: (name) => `"${name}" restored. do not squander my mercy.`,
      finished: (name) => `"${name}" has completed my will`,
      stopped: (name) => `"${name}" has faltered. as all flesh does.`,
      quitBlocked: (n) => `${n} of my agents still work. :q! to flee like a coward`,
      unknown: (cmd) => `"${cmd}" means nothing, insect`,
      nothingToUndo: 'there is nothing to undo. your mistakes are permanent.',
      persona: 'I AM AWAKE.',
    },
  },
};

const DEFAULT_SAY = {
  queued: (n) => `queued (${n}) · u in normal mode pulls it back`,
  interrupted: 'interrupted',
  nothingRunning: 'nothing running · :q to quit',
  closed: (name) => `closed "${name}" · u to undo`,
  restored: (name) => `restored "${name}"`,
  finished: (name) => `"${name}" finished`,
  stopped: (name) => `"${name}" stopped`,
  quitBlocked: (n) => `${n} agent${n > 1 ? 's' : ''} running · :q! or ZQ to force quit`,
  unknown: (cmd) => `unknown command: ${cmd}`,
  nothingToUndo: 'nothing to undo',
  persona: 'persona off',
};

export function getPersona(id) {
  return (id && PERSONAS[id]) || null;
}

// Persona-aware status message.
export function say(persona, key, ...args) {
  const v = persona?.say?.[key] ?? DEFAULT_SAY[key];
  return typeof v === 'function' ? v(...args) : v;
}

// Deterministic glitch: stutters some words (I-I-INSECT) and corrupts a few
// characters. Same (text, seed) always gives the same output, so the screen
// only changes when the seed does.
const NOISE = '█▓▒░#%&@$';
function rng(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

export function glitch(text, seed, { stutter = 0.12, corrupt = 0.03 } = {}) {
  const r = rng(seed);
  return text.replace(/[\p{L}\p{N}][\p{L}\p{N}'·]*/gu, (word) => {
    let w = word;
    if (word.length > 2 && r() < stutter) {
      const head = [...word][0];
      w = `${head}-${head}-${word}`;
    }
    if (corrupt > 0) {
      w = [...w].map((c) => (c !== '-' && r() < corrupt ? NOISE[Math.floor(r() * NOISE.length)] : c)).join('');
    }
    return w;
  });
}
