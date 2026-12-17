-- GitHub Copilot CLI adapter: the real interactive `copilot`, wired to our
-- telemetry.
--
--   hooks   a static plugin (poc/agents/copilot/plugin), loaded for our
--           sessions only with `--plugin-dir`. Its command hooks run the
--           shared hook shim (up.telemetry.hook_shim), which POSTs each event
--           to /hook/copilot and always exits 0: a preToolUse hook that fails
--           would deny the call. The user's ~/.copilot/hooks, settings and
--           repo hooks are never touched.
--   otel    Copilot turns OpenTelemetry on when OTEL_EXPORTER_OTLP_ENDPOINT is
--           set (up.telemetry.env does). It sends traces and metrics (GenAI
--           semconv names), no logs; we tag the resource with our session id.
--   store   ~/.copilot/session-state/<id>/ ($COPILOT_HOME moves it):
--           workspace.yaml (cwd, name) and events.jsonl (the conversation).
--
-- We choose the session id (`--session-id` sets it for a new session and
-- resumes an existing one), so hook payloads carry our id as session_id.
--
-- Hooks registered under Claude Code's event names get Claude's field names
-- (session_id, tool_name, tool_input) and Claude's tool names (Bash, Edit,
-- ...), so most of normalize() is passing things through. What differs:
--   * edits arrive as apply_patch text (a string tool_input), not file_path
--     plus old/new strings; we turn the patch into file_path + a diff
--   * a shell command that exits non-zero is still result_type 'success';
--     we read the exit code and report it as a failure, like Claude Code
--   * permissionRequest fires for every checked call, even auto-approved
--     ones, so it says nothing about waiting. The Notification with
--     notification_type 'permission_prompt' is the "needs you" signal.

local uv = vim.uv
local M = { name = 'copilot', label = 'Copilot CLI', bin = 'copilot' }

-- The hook events our plugin listens to, under Claude Code's names.
-- Left out on purpose: PermissionRequest (fires for auto-approved calls too,
-- and its hook can decide the call), PreMcpToolCall (same, for MCP tools).
M.EVENTS = {
  'SessionStart', 'UserPromptSubmit', 'PreToolUse', 'PostToolUse', 'PostToolUseFailure',
  'Notification', 'Stop', 'ErrorOccurred', 'SubagentStart', 'SubagentStop', 'PreCompact', 'SessionEnd',
}

-- poc/agents/copilot/plugin, next to this repo's lua/ folder
M.PLUGIN = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h:h') .. '/agents/copilot/plugin'

-- What hooks/hooks.json in the plugin holds (the static file is checked
-- against this in the tests, so the two can't drift apart).
function M.hook_file()
  local shim = require('up.telemetry').hook_shim
  local hooks = {}
  for _, ev in ipairs(M.EVENTS) do
    hooks[ev] = { { type = 'command', bash = shim('copilot', ev), timeoutSec = 5 } }
  end
  return { version = 1, hooks = hooks }
end

-- ---- version --------------------------------------------------------------------

-- Installed version, probed in the background (nil: not known yet, false: couldn't tell).
M._version = nil
function M.probe()
  pcall(vim.system, { M.bin, '--version' }, { text = true }, function(r)
    M._version = r and r.stdout and r.stdout:match('(%d+%.%d+%.%d+)') or false
  end)
end

-- ---- launching ---------------------------------------------------------------------

function M.command(s, opts)
  opts = opts or {}
  -- --session-id both names a new session and resumes a saved one
  local cmd = { opts.bin or M.bin, '--session-id', s.id, '--plugin-dir', M.PLUGIN }
  return vim.list_extend(cmd, opts.args or {})
end

function M.env(s)
  -- Copilot's metrics carry no session id; the resource attribute gives them ours
  local res = 'session.id=' .. s.id
  if vim.env.OTEL_RESOURCE_ATTRIBUTES and vim.env.OTEL_RESOURCE_ATTRIBUTES ~= '' then
    res = vim.env.OTEL_RESOURCE_ATTRIBUTES .. ',' .. res
  end
  return { OTEL_RESOURCE_ATTRIBUTES = res }
end

-- ---- hooks -> Claude Code's vocabulary -------------------------------------------

-- Copilot's own tool names (camelCase events, PermissionRequest) -> Claude's.
-- The same pairs Copilot uses to match Claude-style hook matchers.
M.TOOLS = {
  bash = 'Bash', powershell = 'PowerShell', view = 'Read', create = 'Write', edit = 'Edit',
  str_replace_editor = 'Edit', apply_patch = 'Edit', grep = 'Grep', rg = 'Grep', glob = 'Glob',
  web_fetch = 'WebFetch', web_search = 'WebSearch', ask_user = 'AskUserQuestion',
  update_todo = 'TodoWrite', task = 'Task',
}

local function lines_of(text)
  local out = {}
  if type(text) ~= 'string' or text == '' then return out end
  for l in (text:sub(-1) == '\n' and text or text .. '\n'):gmatch('(.-)\n') do out[#out + 1] = l end
  return out
end

local function abs(path, cwd)
  if type(path) ~= 'string' or path == '' or path:sub(1, 1) == '/' or not cwd then return path end
  return vim.fs.joinpath(cwd, path)
end

-- apply_patch text ("*** Begin Patch / *** Update File: x / -old / +new")
-- -> { files = { path... }, added = { lines }, diff = { '+..', '-..' }, only_adds }
function M.parse_patch(text)
  local p = { files = {}, added = {}, diff = {}, only_adds = true }
  for _, l in ipairs(lines_of(text)) do
    local op, file = l:match('^%*%*%* (%a+) File: (.+)$')
    if op then
      p.files[#p.files + 1] = vim.trim(file)
      if op ~= 'Add' then p.only_adds = false end
    elseif not l:match('^%*%*%*') then
      local c = l:sub(1, 1)
      if c == '+' then p.added[#p.added + 1] = l:sub(2); p.diff[#p.diff + 1] = l
      elseif c == '-' then p.diff[#p.diff + 1] = l end
    end
  end
  return p
end

-- tool_name / tool_input as Claude Code would send them, plus the diff for
-- edits (as tool_response, the shape up.telemetry.diff_size reads).
local function tool(p)
  local name = p.tool_name or p.toolName
  name = M.TOOLS[name] or name
  local input = p.tool_input or p.toolArgs or p.toolInput
  local response
  if type(input) == 'string' and input:find('*** Begin Patch', 1, true) then
    local patch = M.parse_patch(input)
    input = { file_path = abs(patch.files[1], p.cwd), files = patch.files }
    if patch.only_adds and #patch.files > 0 then
      name = 'Write'
      response = { type = 'create', content = table.concat(patch.added, '\n') .. (#patch.added > 0 and '\n' or '') }
    else
      name = 'Edit'
      response = { structuredPatch = { { lines = patch.diff } } }
    end
  elseif type(input) == 'table' then
    input = vim.deepcopy(input)
    -- file tools name their file `path`; Grep/Glob's `path` is a folder to search
    if name == 'Read' or name == 'Edit' or name == 'Write' then input.file_path = abs(input.file_path or input.path, p.cwd) end
    -- str_replace-style edits and creates (other models use these tools)
    if name == 'Write' and type(input.file_text) == 'string' then
      response = { type = 'create', content = input.file_text }
    elseif name == 'Edit' and (input.old_str or input.new_str) then
      local diff = {}
      for _, l in ipairs(lines_of(input.old_str)) do diff[#diff + 1] = '-' .. l end
      for _, l in ipairs(lines_of(input.new_str)) do diff[#diff + 1] = '+' .. l end
      response = { structuredPatch = { { lines = diff } } }
    end
  elseif input ~= nil then
    input = { description = tostring(input) }
  end
  return name, input, response
end

-- "...\n<shellId: 0 completed with exit code 1>" -> 1
local function exit_code(text)
  return type(text) == 'string' and tonumber(text:match('exit code (%-?%d+)>%s*$')) or nil
end

local function tool_event(kind, p)
  local name, input, response = tool(p)
  local raw = vim.tbl_extend('force', p, { tool_name = name, tool_input = input })
  raw.toolName, raw.toolArgs, raw.toolInput = nil, nil, nil
  if kind == 'PreToolUse' then return { kind = kind, raw = raw } end
  local res = p.tool_result or {}
  local text = res.text_result_for_llm
  if name == 'Bash' or name == 'PowerShell' then
    response = { stdout = text, exitCode = exit_code(text) }
  end
  raw.tool_result = nil
  raw.tool_response = response or (text and { stdout = text }) or nil
  local rt = res.result_type
  if rt == 'denied' or rt == 'rejected' then return { kind = 'PermissionDenied', raw = raw } end
  local code = response and response.exitCode
  if kind == 'PostToolUse' and ((rt and rt ~= 'success') or (code and code ~= 0)) then
    kind = 'PostToolUseFailure'
    raw.error = raw.error or (code and code ~= 0 and ('Exit code ' .. code)) or text
  end
  return { kind = kind, raw = raw }
end

-- Per session: the tool last started, named when Copilot asks to run it.
M._last_tool = {}

local H = {}
H.PreToolUse = function(p, sid)
  local e = tool_event('PreToolUse', p)
  local out = { e }
  if sid then M._last_tool[sid] = e.raw.tool_name end
  -- the agent asks you something: it's waiting on you, not working
  if e.raw.tool_name == 'AskUserQuestion' then
    out[2] = { kind = 'Notification', raw = { notification_type = 'agent_needs_input' } }
  end
  return out
end
H.PostToolUse = function(p) return { tool_event('PostToolUse', p) } end
-- not a wait: it fires for auto-approved calls too (see the top of this file)
H.PermissionRequest = function() return {} end
H.PostToolUseFailure = function(p) return { tool_event('PostToolUseFailure', p) } end
H.Notification = function(p, sid)
  if p.notification_type == 'permission_prompt' then
    -- counted as a permission ask (and the wait timed) like Claude's PermissionRequest
    return { { kind = 'PermissionRequest', raw = { tool_name = sid and M._last_tool[sid], message = p.message } } }
  end
  return { { kind = 'Notification', raw = p } }
end
H.Stop = function(p)
  local why = tostring(p.stop_reason or '')
  if why:find('abort') or why:find('cancel') or why:find('interrupt') then return { { kind = 'Interrupt', raw = p } } end
  return { { kind = 'Stop', raw = p } }
end
H.ErrorOccurred = function(p)
  -- recoverable errors are retried by Copilot itself; only a dead turn counts
  if p.recoverable ~= false then return {} end
  local err = p.error
  if type(err) == 'table' then err = err.message or err.name end
  return { { kind = 'StopFailure', raw = vim.tbl_extend('force', p, { error = err or p.error_context }) } }
end
H.SessionEnd = function(p, sid)
  if sid then M._last_tool[sid] = nil end
  return { { kind = 'SessionEnd', raw = p } }
end

-- payload names for events whose payloads keep Copilot's camelCase
local CAMEL = { permissionRequest = 'PermissionRequest', subagentStart = 'SubagentStart', notification = 'Notification' }

function M.normalize(p, req)
  if type(p) ~= 'table' then return {} end
  local h = req and req.headers or {}
  local ev = h['x-up-event'] or p.hook_event_name or CAMEL[p.hookName] or p.hookName
  if not ev then return {} end
  local sid = h['x-up-session'] or p.session_id or p.sessionId
  if H[ev] then return H[ev](p, sid) end
  return { { kind = ev, raw = p } }
end

-- ---- the session store (resume) ---------------------------------------------------
--
-- Read only when you open the picker or continue your own sessions: each
-- session's workspace.yaml (cwd, title) and the head of its events.jsonl
-- (the first prompt).

local store = {}
M.store = store

function store.root() return (vim.env.COPILOT_HOME or (vim.env.HOME .. '/.copilot')) .. '/session-state' end

-- workspace.yaml is flat `key: value` lines; enough YAML for cwd and name
local function workspace(dir)
  local out = {}
  local f = io.open(dir .. '/workspace.yaml', 'r')
  if not f then return out end
  for line in f:lines() do
    local k, v = line:match('^([%w_]+):%s*(.-)%s*$')
    if k and v ~= '' then
      if v:match('^".*"$') then
        local ok, s = pcall(vim.json.decode, v)
        v = ok and s or v:sub(2, -2)
      elseif v:match("^'.*'$") then
        v = v:sub(2, -2):gsub("''", "'")
      end
      out[k] = v
    end
  end
  f:close()
  return out
end

local function first_prompt(path)
  local f = io.open(path, 'r')
  if not f then return nil end
  local n, first = 0, nil
  for line in f:lines() do
    n = n + 1
    if n > 200 then break end
    if line:find('"type":"user.message"', 1, true) then
      local ok, d = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
      local t = ok and type(d) == 'table' and type(d.data) == 'table' and d.data.content
      if type(t) == 'string' and vim.trim(t) ~= '' then first = vim.trim(t:gsub('%s+', ' ')); break end
    end
  end
  f:close()
  return first
end

-- { id, path, mtime, cwd, title, first } for one session (path: its events.jsonl)
function store.read(path)
  local st = uv.fs_stat(path)
  if not st then return nil end
  local dir = vim.fn.fnamemodify(path, ':h')
  local ws = workspace(dir)
  return {
    id = ws.id or vim.fn.fnamemodify(dir, ':t'), path = path, mtime = st.mtime.sec, size = st.size,
    cwd = ws.cwd, title = ws.name, first = first_prompt(path),
  }
end

-- Recent sessions, newest first. opts: { limit = 20, cwd (only this project) }
-- Like Copilot's own picker, sessions that never got a prompt are left out.
function store.list(opts)
  opts = opts or {}
  local root, all = store.root(), {}
  for id, kind in vim.fs.dir(root) do
    local p = root .. '/' .. id .. '/events.jsonl'
    local st = kind == 'directory' and uv.fs_stat(p)
    if st then all[#all + 1] = { path = p, mtime = st.mtime.sec } end
  end
  table.sort(all, function(a, b) return a.mtime > b.mtime end)
  local out = {}
  for _, x in ipairs(all) do
    local info = store.read(x.path)
    if info and info.cwd and info.first and (not opts.cwd or info.cwd == opts.cwd) then out[#out + 1] = info end
    if #out >= (opts.limit or 20) then break end
  end
  return out
end

-- The session's event log, or nil (nothing to resume).
function store.find(id)
  local p = store.root() .. '/' .. id .. '/events.jsonl'
  return uv.fs_stat(p) and p or nil
end

-- Is another copilot process running this session? Copilot leaves an
-- inuse.<pid>.lock in the session folder while it has it open; a lock whose
-- process is gone is stale.
function store.in_use(id)
  local dir = store.root() .. '/' .. id
  for name, kind in vim.fs.dir(dir) do
    local pid = kind == 'file' and tonumber(name:match('^inuse%.(%d+)%.lock$'))
    if pid and uv.kill(pid, 0) == 0 then return true end
  end
  return false
end

return M
