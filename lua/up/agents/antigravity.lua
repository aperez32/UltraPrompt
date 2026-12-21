-- Google Antigravity CLI adapter: the real interactive `agy` (Gemini CLI's
-- closed-source successor), wired to our telemetry.
--
--   hooks   agy reads hooks only from hooks.json files: ~/.gemini/config/,
--           an installed plugin, or `.agents/hooks.json` in a workspace
--           folder. `--settings` refuses a "hooks" key. So we keep a folder
--           of our own holding just `.agents/hooks.json` and add it to each
--           session's workspace with `--add-dir`: hooks for our sessions
--           only, nothing of the user's touched. The folder sits in our state
--           dir, outside any git repo, because agy also reads AGENTS.md and
--           .agents/ up to the repo root of every workspace folder.
--           Hooks are command-only and synchronous: each runs the shared
--           curl shim and answers `{}` (no decision, never blocks anything).
--   status  `--settings` (this session only, never saved) sets a statusLine
--           command. agy pipes its state JSON to it on every change: agent
--           state, a pending tool confirmation, context window, model. If the
--           user has a status line of their own it still runs and prints.
--   ids     agy picks its own conversation ids. Hook and status payloads
--           carry them, so we remember ours -> theirs (saved to disk) for
--           resume after a restart.
--   store   ~/.gemini/antigravity-cli/conversation_summaries.db (SQLite, read
--           with the sqlite3 CLI), resumed with `agy --conversation <id>`.
--           Whether one is open elsewhere: agy's own `conversations list`.
--
-- agy's hook events: SessionStart, PreInvocation (before each model call),
-- PostInvocation, PreToolUse, PostToolUse, Stop. There is no prompt hook: the
-- first PreInvocation of a turn (invocationNum 0) carries the prompt as
-- lastUserInput.
--
-- Checked live with agy 1.5.32 (fixtures in agents/antigravity/fixtures are
-- recorded from it): the added hook folder needs no trust prompt of its own
-- (only the project folder gets agy's usual one); SessionStart comes with the
-- first prompt, not at launch, and not at all for a resumed conversation;
-- PreToolUse fires before agy asks to approve a command, and the status line
-- then says agent_state = tool_use with tool_confirmation_pending = true; a
-- failed command is a PostToolUse whose result says "exited with code N" (its
-- error field stays empty); the status line carries no cost; Esc or Ctrl-C (and
-- a denied approval) fire no Stop: the status line just goes idle, where a
-- normal turn's Stop comes about 0.3s before that; /clear changes the
-- conversation id, and SessionStart follows with the next prompt.

local util = require('up.util')
local uv = vim.uv
local M = { name = 'antigravity', label = 'Antigravity', bin = 'agy' }

-- PostInvocation is left out: it tells us nothing PreInvocation doesn't, and
-- every hook is a synchronous process on agy's path.
M.EVENTS = { 'SessionStart', 'PreInvocation', 'PreToolUse', 'PostToolUse', 'Stop' }
local TOOL_EVENTS = { PreToolUse = true, PostToolUse = true }

-- Markers an agy session puts in the environment of the commands it runs; if
-- ULTRAPROMPT was started from one, don't hand them to ours.
M.INHERITED = { 'ANTIGRAVITY_CONVERSATION_ID' }

-- ---- where things live --------------------------------------------------------------

-- agy's data dir (sessions, settings.json). UP_ANTIGRAVITY_HOME: tests.
function M.home()
  return vim.env.UP_ANTIGRAVITY_HOME or (vim.env.HOME .. '/.gemini/antigravity-cli')
end

-- Our own files: the hook workspace folder and the id map.
function M.dir() return vim.fn.stdpath('state') .. '/agents/antigravity' end
function M.hook_dir() return M.dir() .. '/workspace' end

local decode, read_file, write_file = util.decode, util.read_file, util.write_file

-- ---- launching ------------------------------------------------------------------------

-- The hook command: the shared shim, then `{}` (agy logs empty output as a
-- failed hook).
function M.hook_command()
  return require('up.telemetry').hook_shim(M.name) .. "; echo '{}'"
end

-- hooks.json for our workspace folder (agy's own format).
function M.hooks()
  local cmd = { type = 'command', command = M.hook_command(), timeout = 5 }
  local h = {}
  for _, ev in ipairs(M.EVENTS) do
    h[ev] = TOOL_EVENTS[ev] and { { matcher = '*', hooks = { cmd } } } or { cmd }
  end
  return { ultraprompt = h }
end

-- Write the hook folder if it changed; its path, or nil if it can't be written.
function M.ensure_hooks()
  local path = M.hook_dir() .. '/.agents/hooks.json'
  local json = vim.json.encode(M.hooks())
  if read_file(path) == json or write_file(path, json) then return M.hook_dir() end
  return nil
end

-- The user's own statusLine (settings.json may hold comments: then we can't
-- read it, and theirs is replaced for our sessions only).
local function user_status()
  local st = (decode(read_file(M.home() .. '/settings.json') or '') or {}).statusLine
  return type(st) == 'table' and st.enabled ~= false and type(st.command) == 'string' and st or nil
end

-- JSON for `agy --settings`: a status line that posts agy's state to us and
-- still shows the user's line, or agy's built-in one.
function M.settings()
  local post = require('up.telemetry').hook_shim(M.name, 'StatusLine')
  local mine = user_status()
  local line
  if mine then
    line = vim.tbl_extend('force', mine, {
      type = 'command',
      command = 'in=$(cat); printf %s "$in" | ' .. post .. '; printf %s "$in" | ' .. mine.command,
    })
  else
    line = { type = 'command', command = post, stack_with_default = true }
  end
  return vim.json.encode({ statusLine = line })
end

function M.command(s, opts)
  opts = opts or {}
  require('up.telemetry').start()
  local cmd = { opts.bin or M.bin }
  local hooks = M.ensure_hooks()
  if hooks then vim.list_extend(cmd, { '--add-dir', hooks }) end
  vim.list_extend(cmd, { '--settings', M.settings() })
  if s.resume then vim.list_extend(cmd, { '--conversation', M.conversation_of(s.id) or s.id }) end
  vim.list_extend(cmd, opts.args or {})
  local unset = {}
  for _, k in ipairs(M.INHERITED) do
    if vim.env[k] then vim.list_extend(unset, { '-u', k }) end
  end
  if #unset > 0 then cmd = vim.list_extend(vim.list_extend({ 'env' }, unset), cmd) end
  return cmd
end

function M.env() return {} end

-- ---- our session id -> agy's conversation id -------------------------------------------

local ids
local function ids_path() return M.dir() .. '/ids.json' end
local function load_ids()
  if not ids then ids = decode(read_file(ids_path()) or '') or {} end
  return ids
end

function M.conversation_of(sid) return sid and load_ids()[sid] or nil end

function M.remember(sid, conv)
  if not sid or type(conv) ~= 'string' or conv == '' or sid == conv then return end
  local t = load_ids()
  if t[sid] == conv then return end
  t[sid] = conv
  write_file(ids_path(), vim.json.encode(t))
end

-- ---- hooks -> Claude Code's vocabulary ------------------------------------------------

-- agy tool -> Claude tool. Retired names are still sent by older builds.
M.TOOLS = {
  run_command = 'Bash', read_file = 'Read', view_file = 'Read', write_file = 'Write', write_to_file = 'Write',
  edit_file = 'Edit', replace_file_content = 'Edit', multi_replace_file_content = 'MultiEdit',
  grep_search = 'Grep', find_by_name = 'Glob', list_dir = 'LS', search_web = 'WebSearch',
  read_url_content = 'WebFetch', invoke_subagent = 'Task', ask_question = 'AskUserQuestion',
  command_status = 'BashOutput', manage_task = 'BashOutput',
}

local function pick(t, keys)
  for _, k in ipairs(keys) do
    if t[k] ~= nil and t[k] ~= '' then return t[k] end
  end
  return nil
end

-- agy's PascalCase args -> the fields up.stats reads.
local function tool_input(name, args)
  args = type(args) == 'table' and args or {}
  local ti = {
    file_path = pick(args, { 'Path', 'AbsolutePath', 'TargetFile', 'File', 'path', 'file_path' }),
    command = pick(args, { 'CommandLine', 'Command', 'command' }),
    pattern = pick(args, { 'Pattern', 'SearchPattern', 'pattern' }),
    query = pick(args, { 'query', 'Query' }),
    url = pick(args, { 'Url', 'URL', 'url' }),
    description = pick(args, { 'toolSummary', 'Description' }),
  }
  if name == 'call_mcp_tool' then ti.description = tostring(args.ServerName) .. ' ' .. tostring(args.ToolName) end
  return ti
end

local function tool_name(name)
  if name == 'call_mcp_tool' then return 'mcp' end
  return M.TOOLS[name] or name or '?'
end

local lines_of = util.lines_of

-- tool_response shaped like Claude's, for diff counting (up.telemetry.diff_size).
local function tool_response(name, args, result)
  args = type(args) == 'table' and args or {}
  local r = { stdout = type(result) == 'string' and result or nil }
  if name == 'edit_file' or name == 'replace_file_content' then
    local hunk = {}
    for _, l in ipairs(lines_of(args.Target or args.TargetContent)) do hunk[#hunk + 1] = '-' .. l end
    for _, l in ipairs(lines_of(args.Replacement or args.ReplacementContent)) do hunk[#hunk + 1] = '+' .. l end
    r.structuredPatch = { { lines = hunk } }
  elseif (name == 'write_file' or name == 'write_to_file') and type(args.Content or args.CodeContent) == 'string' then
    r.type, r.content = 'create', args.Content or args.CodeContent
  end
  return r
end

-- A shell command that exited non-zero failed (as with Claude's Bash).
local function exit_code(result)
  return type(result) == 'string' and tonumber(result:match('exited with code (%-?%d+)')) or nil
end

-- per session (ours): is a turn open, the last tool, a pending confirmation
local live = {}
local function state(sid)
  live[sid or ''] = live[sid or ''] or {}
  return live[sid or '']
end
M._live = live
-- Once any hook arrived, hooks drive turns; until then the status line does
-- (in case agy didn't load our hooks).
M.hooks_seen = false

local function turn_start(st, prompt)
  if st.turn then return {} end
  st.turn = true
  st.n = (st.n or 0) + 1 -- which turn this is, for idle_check
  st.agent_state = nil
  return { { kind = 'UserPromptSubmit', raw = { prompt = prompt } } }
end

local function turn_end(st, kind, raw)
  st.turn, st.confirm, st.review = false, false, false
  return { { kind = kind, raw = raw or {} } }
end

-- agy went idle with the turn still open: you stopped it (no hook says so).
-- A normal turn's Stop may still be on its way, so wait a moment first.
M.IDLE_GRACE = 1200
local function idle_check(st, sid)
  if st.checking == st.n then return end
  st.checking = st.n
  local n = st.n
  vim.defer_fn(function()
    if st.checking == n then st.checking = nil end
    if not (st.turn and st.n == n and st.agent_state == 'idle') then return end
    for _, e in ipairs(turn_end(st, 'Interrupt')) do
      require('up.events').emit({ src = 'hook', sid = sid, agent = M.name, kind = e.kind, raw = e.raw, d = {} })
    end
  end, M.IDLE_GRACE)
end

local function from_tool(p, st)
  local call = type(p.toolCall) == 'table' and p.toolCall or {}
  local name = tool_name(call.name)
  local raw = { tool_name = name, tool_input = tool_input(call.name, call.args), tool_use_id = call.id }
  if p.hookEventName == 'PreToolUse' then
    st.tool = name
    local out = turn_start(st)
    out[#out + 1] = { kind = 'PreToolUse', raw = raw }
    -- the agent asks you something: it waits on you
    if call.name == 'ask_question' then out[#out + 1] = { kind = 'Notification', raw = { notification_type = 'agent_needs_input' } } end
    return out
  end
  local code = call.name == 'run_command' and exit_code(p.result) or nil
  local err = (type(p.error) == 'string' and p.error ~= '') and p.error or (code and code ~= 0 and p.result) or nil
  raw.error = err
  raw.tool_response = tool_response(call.name, call.args, p.result)
  st.confirm = false
  return { { kind = err and 'PostToolUseFailure' or 'PostToolUse', raw = raw } }
end

local function from_stop(p, st)
  local why = p.terminationReason
  if why == 'USER_CANCELED' then return turn_end(st, 'Interrupt') end
  if why == 'ERROR' or (type(p.error) == 'string' and p.error ~= '') then
    return turn_end(st, 'StopFailure', { error = p.error ~= '' and p.error or why })
  end
  return turn_end(st, 'Stop', { reason = why, background = p.fullyIdle == false or nil })
end

-- Status line JSON: context, model, and waiting on you. It also drives
-- turns while no hook has arrived.
local WORKING = { working = true, tool_use = true }
local function from_status(p, st, sid)
  st.agent_state = p.agent_state
  local out = { {
    kind = 'StatusLine', src = 'status',
    d = { context_window = p.context_window, model = p.model, cost = p.cost, agent_state = p.agent_state, conversation_id = p.conversation_id },
  } }
  local function add(list) vim.list_extend(out, list) end
  if not M.hooks_seen then
    if WORKING[p.agent_state] then add(turn_start(st))
    elseif p.agent_state == 'idle' and st.turn then add(turn_end(st, 'Stop'))
    elseif p.agent_state == 'error' and st.turn then add(turn_end(st, 'StopFailure', { error = 'error' })) end
  elseif p.agent_state == 'idle' and st.turn then
    idle_check(st, sid)
  end
  if p.tool_confirmation_pending and not st.confirm then
    st.confirm = true
    add({ { kind = 'PermissionRequest', raw = { tool_name = st.tool } } })
  elseif not p.tool_confirmation_pending then
    -- approved: it works on, maybe for minutes (denied: it goes idle instead)
    if st.confirm and WORKING[p.agent_state] then add({ { kind = 'PermissionAnswered', raw = {} } }) end
    st.confirm = false
  end
  -- an artifact (e.g. a plan) waits for your review
  if p.agent_state == 'reviewing' and not st.review then
    st.review = true
    add({ { kind = 'Notification', raw = { notification_type = 'agent_needs_input' } } })
  elseif p.agent_state ~= 'reviewing' then
    st.review = false
  end
  return out
end

function M.normalize(p, req)
  if type(p) ~= 'table' then return {} end
  local h = req and req.headers or {}
  local sid = h['x-up-session']
  local kind = h['x-up-event'] or p.hookEventName
  local st = state(sid)
  if kind == 'StatusLine' then
    M.remember(sid, p.conversation_id)
    return from_status(p, st, sid)
  end
  M.hooks_seen = true
  -- a subagent's hooks carry the top-level conversation as rootConversationId
  local sub = p.rootConversationId and p.rootConversationId ~= '' and p.rootConversationId ~= p.conversationId
  M.remember(sid, sub and p.rootConversationId or p.conversationId)
  if TOOL_EVENTS[kind] then return from_tool(p, st) end
  if kind == 'SessionStart' then return { { kind = sub and 'SubagentStart' or 'SessionStart', raw = { model = p.modelName } } } end
  if sub then return kind == 'Stop' and { { kind = 'SubagentStop', raw = {} } } or {} end
  if kind == 'PreInvocation' then
    -- a new prompt right after you stopped the last one: close that turn first
    local out = p.invocationNum == 0 and st.turn and st.agent_state == 'idle' and turn_end(st, 'Interrupt') or {}
    return vim.list_extend(out, turn_start(st, p.lastUserInput))
  end
  if kind == 'Stop' then return from_stop(p, st) end
  return {}
end

-- ---- the conversation store (resume) ----------------------------------------------------

local store = {}
M.store = store

function store.root() return M.home() end
function store.db() return store.root() .. '/conversation_summaries.db' end

-- Rows of a read-only query, or {} (no sqlite3, no database yet).
local function query(sql)
  if not uv.fs_stat(store.db()) or vim.fn.executable('sqlite3') ~= 1 then return {} end
  local ok, r = pcall(function()
    return vim.system({ 'sqlite3', '-readonly', '-json', store.db(), sql }, { text = true }):wait(3000)
  end)
  if not ok or not r or r.code ~= 0 then return {} end
  return decode(r.stdout or '') or {}
end

local function sql_str(s) return "'" .. tostring(s):gsub("'", "''") .. "'" end

local COLS = [[conversation_id, title, preview, step_count, workspace_uris,
  CAST(COALESCE(strftime('%s', last_modified_time), strftime('%s', substr(last_modified_time, 1, 19)), 0) AS INTEGER) AS mtime]]
-- top-level conversations that got at least one step (an empty one can't be resumed)
local WHERE = [[nesting_depth = 0 AND parent_conversation_id = '' AND step_count > 0]]

local function unescape(s) return (s:gsub('%%(%x%x)', function(x) return string.char(tonumber(x, 16)) end)) end

-- The project folder: the first workspace that isn't our hook folder.
-- workspace_uris may be a JSON list or a plain string of file:// URIs.
function store.cwd_of(uris)
  if type(uris) ~= 'string' then return nil end
  local list = decode(uris)
  if type(list) ~= 'table' then list = vim.split(uris, '[,%s]+') end
  for _, u in ipairs(list) do
    local path = type(u) == 'string' and unescape(u:gsub('^file://', ''):gsub('/$', '')) or nil
    if path and path:sub(1, 1) == '/' and path ~= M.hook_dir() then return path end
  end
  return nil
end

local function info_of(row)
  local function text(v) return type(v) == 'string' and v ~= '' and vim.trim((v:gsub('%s+', ' '))) or nil end
  return { id = row.conversation_id, path = row.conversation_id, mtime = tonumber(row.mtime) or 0,
    cwd = store.cwd_of(row.workspace_uris), title = text(row.title), first = text(row.preview) }
end

-- One conversation by agy's id (also what find() returns).
function store.read(id)
  local rows = query(string.format('SELECT %s FROM conversation_summaries WHERE conversation_id = %s AND %s', COLS, sql_str(id), WHERE))
  return rows[1] and info_of(rows[1]) or nil
end

-- Recent conversations, newest first. opts: { limit = 20, cwd }
function store.list(opts)
  opts = opts or {}
  local out = {}
  local rows = query(string.format('SELECT %s FROM conversation_summaries WHERE %s ORDER BY last_modified_time DESC LIMIT 200', COLS, WHERE))
  for _, row in ipairs(rows) do
    local info = info_of(row)
    if info.cwd and (not opts.cwd or info.cwd == opts.cwd) then out[#out + 1] = info end
    if #out >= (opts.limit or 20) then break end
  end
  return out
end

-- Something to resume for this id (ours or agy's)? Returns agy's id.
function store.find(id)
  local info = store.read(M.conversation_of(id) or id)
  return info and info.id or nil
end

-- Open in another agy process? agy knows: `conversations list` marks it active.
function store.in_use(id)
  local conv = M.conversation_of(id) or id
  local ok, r = pcall(function()
    return vim.system({ M.bin, 'conversations', 'list', '--limit', '0' }, { text = true }):wait(3000)
  end)
  if not ok then return false end
  for line in ((r and r.stdout) or ''):gmatch('[^\n]+') do
    if line:find(conv, 1, true) == 1 and line:find('%sactive%s') then return true end
  end
  return false
end

return M
