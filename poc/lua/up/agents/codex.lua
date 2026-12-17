-- OpenAI Codex CLI adapter: the real interactive `codex`, wired to our telemetry.
--
--   hooks   inline `[hooks]` passed as `-c hooks.<Event>=...` overrides, so
--           they live in Codex's "session flags" layer for this process only.
--           Each runs the shared hook shim (up.telemetry.hook_shim), which
--           POSTs the payload to /hook/codex and never decides anything.
--   trust   Codex skips hooks nobody has reviewed. Its trust record is
--           `hooks.state.<key>.trusted_hash`, and the session-flags layer may
--           carry it too, so we pass that as well: our own hooks are trusted
--           for this run, and nothing else is (unlike
--           --dangerously-bypass-hook-trust, which would wave through every
--           hook, the project's included). The hash is Codex's own recipe:
--           sha256 of the normalized hook as sorted, compact JSON. (Any `-c`
--           also makes Codex run without its shared background server, which
--           it notes as a startup warning: a footer badge, not a dialog.)
--           Checked against real models (0.178): no review prompt, hooks fire.
--   tokens  the PostModelRequest hook carries token_usage per model call, so
--           we turn it into `api_request` and need no OpenTelemetry at all
--           (Codex's OTel is chatty, has no session id and logs tool output).
--   store   rollouts in $CODEX_HOME/sessions/YYYY/MM/DD/rollout-<ts>-<id>.jsonl,
--           titles in $CODEX_HOME/session_index.jsonl, resumed with
--           `codex resume <id>` (same id, same file).
--
-- Codex picks its own session ids. Our id reaches every hook as x-up-session
-- (from $UP_SESSION); SessionStart pairs it with Codex's, and we keep that
-- pairing on disk so :UpResume and restarts can find the rollout again.
-- SessionStart only fires with the first prompt, so a session nobody typed
-- into has no pairing, and no rollout either: nothing to resume.

local uv = vim.uv
local M = { name = 'codex', label = 'Codex', bin = 'codex' }

-- Codex hook event -> its key label (part of the trust key and hash). Left
-- out: PreModelRequest (PostModelRequest has everything we use).
M.EVENTS = {
  SessionStart = 'session_start', SessionEnd = 'session_end', UserPromptSubmit = 'user_prompt_submit',
  PreToolUse = 'pre_tool_use', PermissionRequest = 'permission_request', PostToolUse = 'post_tool_use',
  Stop = 'stop', Interrupt = 'interrupt', SubagentStart = 'subagent_start', SubagentStop = 'subagent_stop',
  PreCompact = 'pre_compact', PostCompact = 'post_compact', PostModelRequest = 'post_model_request',
}
-- SessionEnd / Interrupt hooks may take at most 3s; the shim gives up by then.
M.TIMEOUT = 3

local function sorted_events()
  local list = vim.tbl_keys(M.EVENTS)
  table.sort(list)
  return list
end

-- ---- version --------------------------------------------------------------------

M._version = nil
function M.probe()
  pcall(vim.system, { M.bin, '--version' }, { text = true }, function(r)
    M._version = r and r.stdout and r.stdout:match('(%d+%.%d+%.%d+)') or false
  end)
end

-- ---- launching ---------------------------------------------------------------------

-- A TOML basic string.
local function toml_str(s)
  return '"' .. s:gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('\n', '\\n') .. '"'
end

-- Codex's trust hash for one command hook: sha256 over the normalized hook
-- (event label + group, None fields left out) as compact JSON with sorted keys.
function M.trust_hash(event, command)
  local handler = string.format('{"async":false,"command":%s,"timeout":%d,"type":"command"}', vim.json.encode(command), M.TIMEOUT)
  return 'sha256:' .. vim.fn.sha256(string.format('{"event_name":"%s","hooks":[%s]}', M.EVENTS[event], handler))
end

-- `-c` overrides: one hook per event, plus the trust record for each.
function M.config_args()
  local tel = require('up.telemetry')
  local args, trust = {}, {}
  for _, ev in ipairs(sorted_events()) do
    local cmd = tel.hook_shim(M.name, ev)
    vim.list_extend(args, { '-c', string.format('hooks.%s=[{hooks=[{type="command",command=%s,timeout=%d}]}]', ev, toml_str(cmd), M.TIMEOUT) })
    trust[#trust + 1] = string.format('"/<session-flags>/config.toml:%s:0:0"={trusted_hash="%s"}', M.EVENTS[ev], M.trust_hash(ev, cmd))
  end
  vim.list_extend(args, { '-c', 'hooks.state={' .. table.concat(trust, ',') .. '}' })
  return args
end

-- s = { id (ours), cwd, resume }. Resuming our own id means resuming the Codex
-- session it was paired with; a Codex id from the picker resumes as is.
function M.command(s, opts)
  opts = opts or {}
  local cmd = { opts.bin or M.bin }
  if s.resume then vim.list_extend(cmd, { 'resume', M.store.codex_id(s.id) }) end
  vim.list_extend(cmd, M.config_args())
  return vim.list_extend(cmd, opts.args or {})
end

function M.env() return {} end

-- ---- hooks -> Claude Code's vocabulary --------------------------------------------

-- Codex already reports shell commands as Bash (also the ones a model in code
-- mode runs from its JS `exec` tool: hooks see the nested calls, never
-- `exec` itself). Its other tools, renamed to the Claude tool that does the
-- same job.
M.TOOLS = { update_plan = 'TodoWrite', spawn_agent = 'Task', view_image = 'Read' }

-- An apply_patch envelope -> the files it touches and structuredPatch-like
-- hunks ('+'/'-' lines), so diff counting works unchanged.
function M.parse_patch(text)
  local files, hunk, adds = {}, nil, 0
  for line in (text or ''):gmatch('[^\n]*') do
    local op, path = line:match('^%*%*%* (%a+) File: (.+)$')
    if op then
      files[#files + 1] = { op = op, path = path }
      hunk = { lines = {} }
      files[#files].hunk = hunk
      if op == 'Add' then adds = adds + 1 end
    elseif hunk and not line:match('^%*%*%*') and (line:sub(1, 1) == '+' or line:sub(1, 1) == '-') then
      table.insert(hunk.lines, line)
    end
  end
  local hunks = {}
  for _, f in ipairs(files) do hunks[#hunks + 1] = f.hunk end
  return files, hunks, #files > 0 and adds == #files
end

local function abs(cwd, path)
  if not path or path:sub(1, 1) == '/' or not cwd then return path end
  return cwd .. '/' .. path
end

-- Claude-shaped tool fields for a Codex tool payload.
local function tool(p)
  local name, input = p.tool_name, type(p.tool_input) == 'table' and p.tool_input or {}
  if name == 'apply_patch' then
    local files, hunks, created = M.parse_patch(input.command)
    local first = files[1]
    return {
      tool_name = created and 'Write' or 'Edit',
      tool_input = { file_path = first and abs(p.cwd, first.path), files = #files },
      hunks = hunks,
    }
  end
  return { tool_name = M.TOOLS[name] or name, tool_input = input }
end

local function decode(line)
  local ok, d = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
  return ok and type(d) == 'table' and d or nil
end

-- How a shell call ended, from the rollout. The Bash PostToolUse payload has
-- only the output, not the exit code, but Codex has already written the
-- finished item (exit_code, status, duration) when the hook runs.
function M.exec_result(path, call_id)
  if type(path) ~= 'string' or type(call_id) ~= 'string' then return nil end
  local f = io.open(path, 'r')
  if not f then return nil end
  local size = f:seek('end')
  f:seek('set', math.max(0, size - 262144))
  local tail = f:read('*a') or ''
  f:close()
  local needle, found = '"id":"' .. call_id .. '"', nil
  for line in tail:gmatch('[^\n]+') do
    if line:find('"item_completed"', 1, true) and line:find(needle, 1, true) then found = line end
  end
  local d = found and decode(found)
  local item = d and type(d.payload) == 'table' and d.payload.item
  return type(item) == 'table' and item or nil
end

-- What a sandbox refusal prints (macOS Seatbelt, Linux Landlock / bwrap).
M.DENIED = { 'Operation not permitted', 'Read%-only file system', 'Permission denied' }

-- Did a PostToolUse fail, and with which exit code? Codex has no failure
-- event. apply_patch answers "Exit code: N ..."; for shell calls we ask the
-- rollout. A command the sandbox refused gets no finished item there at all
-- (seen with real models, 0.178): then its output is all we have.
function M.failed(p)
  local r = p.tool_response
  if type(r) == 'string' then
    local code = tonumber(r:match('^Exit code: (%d+)'))
    if code then return code ~= 0, code end
    if p.tool_name == 'apply_patch' then return not r:find('Success', 1, true), nil end
  end
  if p.tool_name == 'Bash' then
    local item = M.exec_result(p.transcript_path, p.tool_use_id)
    if item then
      local code = tonumber(item.exit_code)
      return (code ~= nil and code ~= 0) or item.status == 'failed', code, item.duration
    end
    if type(r) == 'string' then
      for _, pat in ipairs(M.DENIED) do
        if r:find(pat) then return true, nil end
      end
    end
  end
  return false
end

local function base(p)
  return { session_id = p.session_id, cwd = p.cwd, model = p.model, turn_id = p.turn_id }
end

local N = {}

-- Fires on the first prompt (not at launch), and again for resume, /clear,
-- /fork and after a compaction. A compaction can happen mid-turn: it only
-- re-pairs, so the session doesn't look idle while it works.
N.SessionStart = function(p, req)
  M.store.pair(req.headers['x-up-session'], p.session_id, p.transcript_path)
  if p.source == 'compact' then return {} end
  return { { kind = 'SessionStart', raw = vim.tbl_extend('force', base(p), { source = p.source }) } }
end

N.UserPromptSubmit = function(p) return { { kind = 'UserPromptSubmit', raw = vim.tbl_extend('force', base(p), { prompt = p.prompt }) } } end

N.PreToolUse = function(p)
  local t = tool(p)
  return { { kind = 'PreToolUse', raw = vim.tbl_extend('force', base(p), { tool_name = t.tool_name, tool_input = t.tool_input, tool_use_id = p.tool_use_id }) } }
end

N.PermissionRequest = function(p)
  local t = tool(p)
  return { { kind = 'PermissionRequest', raw = vim.tbl_extend('force', base(p), { tool_name = t.tool_name, tool_input = t.tool_input }) } }
end

N.PostToolUse = function(p)
  local t = tool(p)
  local bad, code, took = M.failed(p)
  local out = type(p.tool_response) == 'string' and p.tool_response or nil
  local raw = vim.tbl_extend('force', base(p), { tool_name = t.tool_name, tool_input = t.tool_input, tool_use_id = p.tool_use_id })
  if type(took) == 'table' then raw.duration_ms = math.floor((tonumber(took.secs) or 0) * 1000 + (tonumber(took.nanos) or 0) / 1e6) end
  if bad then
    raw.error = (code and ('exit ' .. code .. ': ') or '') .. (out or ''):sub(1, 300)
    return { { kind = 'PostToolUseFailure', raw = raw } }
  end
  raw.tool_response = t.hunks and { structuredPatch = t.hunks } or { stdout = out, exit_code = code }
  return { { kind = 'PostToolUse', raw = raw } }
end

N.Stop = function(p) return { { kind = 'Stop', raw = base(p) } } end
N.Interrupt = function(p) return { { kind = 'Interrupt', raw = base(p) } } end
N.SessionEnd = function(p) return { { kind = 'SessionEnd', raw = vim.tbl_extend('force', base(p), { reason = p.reason }) } } end
for _, ev in ipairs({ 'SubagentStart', 'SubagentStop', 'PreCompact', 'PostCompact' }) do
  N[ev] = function(p) return { { kind = ev, raw = vim.tbl_extend('force', base(p), { agent_type = p.agent_type, trigger = p.trigger }) } } end
end

-- One model call -> the OTel-style `api_request` up.stats counts. OpenAI's
-- input_tokens include the cached ones; Claude's don't, so split them.
N.PostModelRequest = function(p)
  local u = type(p.token_usage) == 'table' and p.token_usage or nil
  if not u then return {} end
  local cached = tonumber(u.cached_input_tokens) or 0
  local d = {
    model = p.model, input_tokens = math.max(0, (tonumber(u.input_tokens) or 0) - cached),
    output_tokens = tonumber(u.output_tokens) or 0, cache_read_tokens = cached,
    cache_creation_tokens = tonumber(u.cache_write_input_tokens) or 0,
    reasoning_tokens = tonumber(u.reasoning_output_tokens) or 0, status = p.status,
  }
  local out = { { kind = 'api_request', src = 'hook', d = d } }
  if p.status == 'failed' then out[#out + 1] = { kind = 'api_error', d = { error = p.error } } end
  return out
end

function M.normalize(p, req)
  if type(p) ~= 'table' then return {} end
  req = req or { headers = {} }
  req.headers = req.headers or {}
  local ev = req.headers['x-up-event'] or p.hook_event_name
  local fn = N[ev]
  return fn and fn(p, req) or {}
end

-- ---- the session store (resume) ---------------------------------------------------

local store = {}
M.store = store

function store.home() return vim.env.CODEX_HOME or (vim.env.HOME .. '/.codex') end
function store.root() return store.home() .. '/sessions' end

-- Our session id -> Codex's, kept across restarts. A small JSON file in our
-- own state dir (never in CODEX_HOME).
local pairs_cache
local function pairs_path() return vim.fn.stdpath('state') .. '/codex-sessions.json' end

local function load_pairs()
  if pairs_cache then return pairs_cache end
  pairs_cache = {}
  local f = io.open(pairs_path(), 'r')
  if f then
    local d = decode(f:read('*a') or '')
    f:close()
    if d then pairs_cache = d end
  end
  return pairs_cache
end

-- Remember that our session `ours` runs Codex session `id` (the latest one
-- wins: /new or /clear inside Codex starts another).
function store.pair(ours, id, path)
  if not ours or not id or ours == id then return end
  local map = load_pairs()
  local cur = map[ours]
  if cur and cur.id == id then return end
  map[ours] = { id = id, path = path, at = os.time() }
  -- keep the newest 500 pairings
  local keys = vim.tbl_keys(map)
  if #keys > 500 then
    table.sort(keys, function(a, b) return (map[a].at or 0) > (map[b].at or 0) end)
    for i = 501, #keys do map[keys[i]] = nil end
  end
  vim.fn.mkdir(vim.fn.fnamemodify(pairs_path(), ':h'), 'p')
  local tmp = pairs_path() .. '.tmp'
  local f = io.open(tmp, 'w')
  if f then f:write(vim.json.encode(map)); f:close(); os.rename(tmp, pairs_path()) end
end

-- Codex's id for one of ours (or the id itself: it may be Codex's already).
function store.codex_id(id)
  local p = load_pairs()[id]
  return p and p.id or id
end

-- Thread names Codex gave (or the user set): the last line per id wins.
local function titles()
  local out = {}
  local f = io.open(store.home() .. '/session_index.jsonl', 'r')
  if not f then return out end
  for line in f:lines() do
    local d = decode(line)
    if d and d.id and type(d.thread_name) == 'string' and d.thread_name ~= '' then out[d.id] = d.thread_name end
  end
  f:close()
  return out
end

local function text_of(content)
  if type(content) ~= 'table' then return nil end
  for _, b in ipairs(content) do
    if type(b) == 'table' and (b.type == 'input_text' or b.type == 'text') and type(b.text) == 'string' then return b.text end
  end
  return nil
end

-- Injected context Codex files as user messages, not something you typed.
local function typed(t)
  return t and not t:match('^%s*<') and not t:match('^# AGENTS%.md') and not t:match('^%s*$')
end

-- { id, path, mtime, cwd, title, first, sub } for one rollout. Only its head:
-- the session_meta line and the first prompt.
function store.read(path, names)
  local st = uv.fs_stat(path)
  if not st then return nil end
  local info = { id = path:match('(%x+%-%x+%-%x+%-%x+%-%x+)%.jsonl$'), path = path, mtime = st.mtime.sec, size = st.size }
  local f = io.open(path, 'r')
  if not f then return nil end
  local n = 0
  for line in f:lines() do
    n = n + 1
    if n > 300 or (info.cwd and info.first) then break end
    local d = decode(line)
    local p = d and d.payload
    if type(p) == 'table' then
      if d.type == 'session_meta' then
        info.id, info.cwd = p.id or info.id, p.cwd
        -- sub-agent threads keep rollouts too; they aren't yours to resume
        info.sub = p.thread_source ~= nil and p.thread_source ~= 'user'
      elseif d.type == 'response_item' and p.type == 'message' and p.role == 'user' and not info.first then
        local t = text_of(p.content)
        if typed(t) then info.first = vim.trim(t:gsub('%s+', ' ')) end
      end
    end
  end
  f:close()
  info.title = (names or titles())[info.id]
  return info
end

local function rollouts()
  local root, all = store.root(), {}
  for _, p in ipairs(vim.fn.glob(root .. '/*/*/*/rollout-*.jsonl', true, true)) do
    local st = uv.fs_stat(p)
    if st then all[#all + 1] = { path = p, mtime = st.mtime.sec } end
  end
  table.sort(all, function(a, b) return a.mtime > b.mtime end)
  return all
end

-- Recent sessions, newest first. opts: { limit = 20, cwd (only this project) }
function store.list(opts)
  opts = opts or {}
  local out, names = {}, titles()
  for _, x in ipairs(rollouts()) do
    local info = store.read(x.path, names)
    if info and info.cwd and info.first and not info.sub and (not opts.cwd or info.cwd == opts.cwd) then out[#out + 1] = info end
    if #out >= (opts.limit or 20) then break end
  end
  return out
end

-- The rollout of a session (our id or Codex's), or nil. One without a prompt
-- in it has nothing to resume.
function store.find(id)
  local pair = load_pairs()[id]
  local cid = store.codex_id(id)
  local path = pair and pair.path and uv.fs_stat(pair.path) and pair.path
    or vim.fn.glob(store.root() .. '/*/*/*/rollout-*-' .. cid .. '.jsonl', true, true)[1]
  local info = path and store.read(path, {})
  return info and info.first and path or nil
end

-- Is another codex process running this session? Codex holds a lock file per
-- thread while it writes; ask who has it open (lsof), else look for a
-- `codex resume <id>` command line.
function store.in_use(id)
  local cid = store.codex_id(id)
  local lock = store.home() .. '/thread-writer-locks/' .. cid .. '.lock'
  if uv.fs_stat(lock) and vim.fn.executable('lsof') == 1 then
    local r = vim.system({ 'lsof', '-t', lock }, { text = true }):wait(2000)
    return r ~= nil and vim.trim(r.stdout or '') ~= ''
  end
  local r = vim.system({ 'ps', '-A', '-o', 'command=' }, { text = true }):wait(2000)
  for line in ((r and r.stdout) or ''):gmatch('[^\n]+') do
    if line:find('resume ' .. cid, 1, true) and line:find('%f[%w]codex%f[%W]') and not line:find('nvim', 1, true) then return true end
  end
  return false
end

return M
