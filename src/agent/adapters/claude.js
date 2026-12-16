// Claude Code adapter: `claude -p` in bidirectional stream-json mode.

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { countLines, countPatch, countReplace, add } from '../../game/diff.js';

const KIND = {
  Edit: 'edit', MultiEdit: 'edit', NotebookEdit: 'edit', Write: 'write',
  Bash: 'shell', BashOutput: 'shell', Read: 'read', Grep: 'search', Glob: 'search', LS: 'search',
  Task: 'subagent', Agent: 'subagent', WebFetch: 'web', WebSearch: 'web',
};

const MODES = {
  edits: ['--permission-mode', 'acceptEdits'],
};

function rel(p, cwd) {
  if (!p) return '';
  if (cwd && p.startsWith(cwd + '/')) return p.slice(cwd.length + 1);
  const home = os.homedir();
  return p.startsWith(home + '/') ? '~' + p.slice(home.length) : p;
}

export function summarize(name, input = {}, cwd) {
  if (input.file_path || input.notebook_path) return rel(input.file_path || input.notebook_path, cwd);
  if (name === 'Bash') return String(input.command || '').split('\n')[0];
  if (input.pattern) return String(input.pattern) + (input.path ? ` in ${rel(input.path, cwd)}` : '');
  if (input.description) return String(input.description);
  if (input.url) return String(input.url);
  if (input.query) return String(input.query);
  if (input.path) return rel(input.path, cwd);
  return '';
}

export function toolDiff(name, input = {}, result) {
  if (result && Array.isArray(result.structuredPatch) && result.structuredPatch.length) {
    return countPatch(result.structuredPatch);
  }
  switch (name) {
    case 'Write':
      if (result && result.type === 'update') return { added: 0, removed: 0 };
      return { added: countLines(input.content), removed: 0 };
    case 'Edit':
      return countReplace(input.old_string, input.new_string);
    case 'MultiEdit':
      return (input.edits || []).reduce((acc, e) => add(acc, countReplace(e.old_string, e.new_string)), { added: 0, removed: 0 });
    case 'NotebookEdit':
      return { added: countLines(input.new_source), removed: 0 };
  }
  return null;
}

function toolResultText(content) {
  if (typeof content === 'string') return content;
  if (Array.isArray(content)) return content.map((c) => (c.type === 'text' ? c.text : '')).join('\n');
  return '';
}

export function parse(obj, st) {
  const out = [];
  switch (obj.type) {
    case 'system':
      if (obj.subtype === 'init') {
        st.cwd = obj.cwd || st.cwd;
        out.push({ type: 'ready', sessionId: obj.session_id, model: obj.model });
      }
      break;

    case 'stream_event': {
      if (obj.parent_tool_use_id) break;
      const e = obj.event || {};
      if (e.type === 'message_start') st.msgId = e.message?.id;
      else if (e.type === 'content_block_delta' && e.delta?.type === 'text_delta') {
        st.streamed.add(st.msgId);
        out.push({ type: 'text.delta', text: e.delta.text });
      }
      break;
    }

    case 'assistant': {
      if (obj.parent_tool_use_id) break;
      const m = obj.message || {};
      for (const c of m.content || []) {
        if (c.type === 'text' && c.text && !st.streamed.has(m.id)) {
          out.push({ type: 'text.delta', text: c.text });
        } else if (c.type === 'tool_use') {
          st.tools.set(c.id, { name: c.name, input: c.input || {} });
          out.push({ type: 'tool.start', id: c.id, name: c.name, kind: KIND[c.name] || 'other', summary: summarize(c.name, c.input, st.cwd) });
        }
      }
      break;
    }

    case 'user': {
      if (obj.parent_tool_use_id) break;
      const content = obj.message?.content;
      if (!Array.isArray(content)) break;
      const results = content.filter((c) => c.type === 'tool_result');
      for (const c of results) {
        const tool = st.tools.get(c.tool_use_id);
        st.tools.delete(c.tool_use_id);
        const ok = !c.is_error;
        const ev = { type: 'tool.end', id: c.tool_use_id, ok };
        if (ok && tool) {
          const diff = toolDiff(tool.name, tool.input, results.length === 1 ? obj.tool_use_result : null);
          if (diff) ev.diff = { file: rel(tool.input.file_path, st.cwd), ...diff };
        }
        if (!ok) ev.error = toolResultText(c.content).split('\n')[0].slice(0, 300);
        out.push(ev);
      }
      break;
    }

    case 'result': {
      const total = Number(obj.total_cost_usd) || 0;
      const delta = total >= st.lastCost ? total - st.lastCost : total;
      st.lastCost = total;
      if (delta > 0) out.push({ type: 'usage', costUsd: delta });
      for (const d of obj.permission_denials || []) {
        out.push({ type: 'denied', tool: d.tool_name, summary: summarize(d.tool_name, d.tool_input, st.cwd) });
      }
      const ok = obj.subtype === 'success' && !obj.is_error;
      out.push({
        type: 'turn.end', ok, durationMs: obj.duration_ms,
        error: ok ? undefined : String(obj.result || obj.subtype || 'error').slice(0, 500),
      });
      st.streamed.clear();
      break;
    }
  }
  return out;
}

// ---- history restore from Claude's own session logs -------------------------

function configDir() {
  return process.env.CLAUDE_CONFIG_DIR || path.join(os.homedir(), '.claude');
}

const slug = (p) => p.replace(/[^A-Za-z0-9]/g, '-');

export function findLog(sessionId, cwd) {
  const root = path.join(configDir(), 'projects');
  const dirs = new Set([slug(cwd)]);
  try { dirs.add(slug(fs.realpathSync(cwd))); } catch {}
  for (const d of dirs) {
    const f = path.join(root, d, sessionId + '.jsonl');
    if (fs.existsSync(f)) return f;
  }
  try {
    for (const d of fs.readdirSync(root)) {
      const f = path.join(root, d, sessionId + '.jsonl');
      if (fs.existsSync(f)) return f;
    }
  } catch {}
  return null;
}

// Parse a session log into transcript entries (see session.js for the shape).
export function parseLog(text, cwd, limit = 400) {
  const entries = [];
  const byTool = new Map();
  for (const line of text.split('\n')) {
    if (!line) continue;
    let o;
    try { o = JSON.parse(line); } catch { continue; }
    if (o.isSidechain || o.isMeta) continue;
    const content = o.message?.content;
    if (o.type === 'user') {
      if (typeof content === 'string') {
        if (!content.startsWith('<')) entries.push({ kind: 'user', text: content });
      } else if (Array.isArray(content)) {
        for (const c of content) {
          if (c.type === 'text' && c.text && !c.text.startsWith('<')) entries.push({ kind: 'user', text: c.text });
          if (c.type === 'tool_result' && byTool.has(c.tool_use_id)) byTool.get(c.tool_use_id).status = c.is_error ? 'err' : 'ok';
        }
      }
    } else if (o.type === 'assistant' && Array.isArray(content)) {
      for (const c of content) {
        if (c.type === 'text' && c.text) entries.push({ kind: 'text', text: c.text });
        else if (c.type === 'tool_use') {
          const e = { kind: 'tool', id: c.id, name: c.name, toolKind: KIND[c.name] || 'other', summary: summarize(c.name, c.input, cwd), status: 'ok' };
          byTool.set(c.id, e);
          entries.push(e);
        }
      }
    }
  }
  return entries.slice(-limit);
}

export async function loadHistory({ sessionId, cwd }) {
  const f = findLog(sessionId, cwd);
  if (!f) return null;
  const text = await fs.promises.readFile(f, 'utf8');
  return parseLog(text, cwd);
}

export const claude = {
  id: 'claude',
  label: 'CLAUDE',
  driver: 'persistent',
  bin: process.env.ULTRAPROMPT_CLAUDE_BIN || 'claude',
  argv({ sessionId, resume, model, mode = 'edits', appendSystemPrompt }) {
    return [
      '-p', '--input-format', 'stream-json', '--output-format', 'stream-json',
      '--verbose', '--include-partial-messages',
      ...(MODES[mode] || MODES.edits),
      ...(resume ? ['--resume', sessionId] : ['--session-id', sessionId]),
      ...(model ? ['--model', model] : []),
      ...(appendSystemPrompt ? ['--append-system-prompt', appendSystemPrompt] : []),
    ];
  },
  encode(text) {
    return JSON.stringify({ type: 'user', message: { role: 'user', content: text } }) + '\n';
  },
  newParseState() {
    return { lastCost: 0, tools: new Map(), streamed: new Set(), msgId: null, cwd: null };
  },
  parse,
  loadHistory,
};
