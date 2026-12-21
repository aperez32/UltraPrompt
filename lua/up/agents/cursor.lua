-- Cursor CLI adapter: the real interactive `cursor-agent`, wired to our
-- telemetry. (Cursor is becoming "Grok Build"; the installed CLI still calls
-- itself Cursor Agent, and only `cursor-agent` is on PATH.)
--
--   id      we choose it: `--new-session-id <uuid>` (a hidden flag: "Create a
--           new session with a caller-provided ID"), and `--resume <id>` brings
--           it back. Our ids are UUIDv4, which is what it accepts.
--   hooks   a static plugin (agents/cursor/ultraprompt), loaded for our
--           sessions only with `--plugin-dir`. Its command hooks run the
--           shared hook shim, which POSTs to /hook/cursor and always exits 0.
--           ~/.cursor/hooks.json and the project's .cursor/hooks.json are
--           never touched.
--   turns   the interactive CLI runs beforeSubmitPrompt / stop /
--           afterAgentResponse only when ~/.cursor/hooks.json or the
--           project's hooks.json has them, never for plugin hooks (seen live
--           on 2026.12.15: sessionStart, pre/postToolUse(Failure),
--           afterFileEdit and sessionEnd arrive; those three never do). So
--           prompts and turn ends come from its transcript instead, which we
--           follow (see "watching" below). If a later version does run them
--           for plugins, the hooks win and the transcript stops reporting
--           turns. sessionStart fires for a new chat only, not on --resume.
--   otel    none: the CLI exports no OpenTelemetry of its own.
--   model   don't pass --model in opts.args lightly: the CLI saves it as the
--           user's default model (~/.cursor/cli-config.json).
--   store   <config>/chats/<md5 of cwd>/<id>/meta.json (title, cwd,
--           hasConversation) next to its store.db; <config> is
--           $CURSOR_CONFIG_DIR, $XDG_CONFIG_HOME/cursor or ~/.cursor.
--           Transcripts: <data>/projects/<slug of cwd>/agent-transcripts/
--           <id>/<id>.jsonl, <data> = $CURSOR_DATA_DIR or ~/.cursor.
--
-- normalize() turns Cursor's hook payloads into Claude Code's: tool names
-- (Shell -> Bash, Write -> Write/Edit, ...), duration -> duration_ms, a shell
-- command's exit code -> success or failure, afterFileEdit's edits -> a
-- structuredPatch on the PostToolUse. Payloads carry the user's email and
-- workspace roots; only the fields the app uses are passed on.
--
-- No hook says "waiting for you" (no Notification / PermissionRequest step),
-- and preToolUse runs before the approval question, not after it. So the
-- transcript watcher also reads the bottom of the session's terminal: one of
-- M.PROMPTS there is a PermissionRequest for the open tool call; the call's
-- postToolUse(Failure) ends the wait. Cursor's desktop notification ("Cursor
-- needs your input", OSC 9/777/99, sent only while its terminal is unfocused;
-- not seen in a Neovim terminal) is read by M.osc(), for whoever wires
-- TermRequest up.

local util = require('up.util')
local uv = vim.uv
local M = { name = 'cursor', label = 'Cursor', bin = 'cursor-agent' }

-- The plugin's hook steps (Cursor's names).
-- Left out on purpose: beforeShellExecution / beforeReadFile /
-- beforeMCPExecution (they can deny, and fail closed when a hook breaks),
-- afterShellExecution / afterMCPExecution (postToolUse has the same),
-- afterAgentResponse / afterAgentThought (the reply text; not used).
M.EVENTS = {
  'sessionStart', 'beforeSubmitPrompt', 'preToolUse', 'postToolUse', 'postToolUseFailure',
  'afterFileEdit', 'subagentStart', 'subagentStop', 'preCompact', 'stop', 'sessionEnd',
}

-- agents/cursor/ultraprompt (the folder name is the plugin's name)
M.PLUGIN = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h:h') .. '/agents/cursor/ultraprompt'

-- What hooks/hooks.json in the plugin holds (the tests check the static file
-- against this, so they can't drift apart). Cursor may hand the payload to
-- the command as a here-document, which would feed only the last command of
-- a list, so the shim runs as one { group; }.
function M.hook_file()
  local shim = require('up.telemetry').hook_shim
  local hooks = {}
  for _, ev in ipairs(M.EVENTS) do
    hooks[ev] = { { command = '{ ' .. shim('cursor', ev) .. '; }', timeout = 5 } }
  end
  return { version = 1, hooks = hooks }
end

-- If ULTRAPROMPT runs inside a Cursor agent's shell, its markers shouldn't
-- leak into our sessions.
M.INHERITED = { 'CURSOR_CONVERSATION_ID', 'CURSOR_REQUEST_ID', 'CURSOR_AGENT_PERSIST_SESSION', 'CURSOR_TRANSCRIPT_PATH' }

-- ---- launching ---------------------------------------------------------------------

function M.command(s, opts)
  opts = opts or {}
  local cmd = { opts.bin or M.bin, s.resume and '--resume' or '--new-session-id', s.id, '--plugin-dir', M.PLUGIN }
  vim.list_extend(cmd, opts.args or {})
  local unset = {}
  for _, k in ipairs(M.INHERITED) do
    if vim.env[k] then vim.list_extend(unset, { '-u', k }) end
  end
  if #unset > 0 then cmd = vim.list_extend(vim.list_extend({ 'env' }, unset), cmd) end
  M.watch(s)
  return cmd
end

-- Hooks find our server through UP_URL / UP_TOKEN / UP_SESSION, which every
-- session gets; nothing Cursor-specific is needed.
function M.env() return {} end

-- ---- the store (resume) ------------------------------------------------------------

local store = {}
M.store = store

local function env_dir(name)
  local v = vim.env[name]
  return v and vim.trim(v) ~= '' and v or nil
end

-- Same lookups as the CLI's own.
function store.config_dir()
  local xdg = env_dir('XDG_CONFIG_HOME')
  return env_dir('CURSOR_CONFIG_DIR') or (xdg and xdg .. '/cursor') or (vim.env.HOME .. '/.cursor')
end
function store.data_dir() return env_dir('CURSOR_DATA_DIR') or (vim.env.HOME .. '/.cursor') end

-- A project's folder name under <data>/projects: '/Users/me/app' -> 'Users-me-app'
function store.slug(path)
  return (path:gsub('[^%w]', '-'):gsub('%-+', '-'):gsub('^%-+', ''):gsub('%-+$', ''))
end

function store.transcript(id, cwd)
  local real = uv.fs_realpath(cwd) or cwd
  return string.format('%s/projects/%s/agent-transcripts/%s/%s.jsonl', store.data_dir(), store.slug(real), id, id)
end

local decode = util.decode

local read_file = util.read_file

-- What you typed, from a transcript line's text: Cursor wraps it in
-- <user_query> tags; other bracketed blocks are context it added.
local function prompt_text(d)
  local content = type(d.message) == 'table' and d.message.content
  if type(content) ~= 'table' then return nil end
  for _, b in ipairs(content) do
    if type(b) == 'table' and b.type == 'text' and type(b.text) == 'string' then
      local t = b.text:match('<user_query>%s*(.-)%s*</user_query>') or b.text
      if not t:match('^%s*<') then return vim.trim(t) end
    end
  end
  return nil
end

local function first_prompt(path)
  local f = io.open(path, 'r')
  if not f then return nil end
  local n, first = 0, nil
  for line in f:lines() do
    n = n + 1
    local d = n <= 200 and decode(line)
    if d and d.role == 'user' then first = prompt_text(d) end
    if first or n > 200 then break end
  end
  f:close()
  return first and vim.trim(first:gsub('%s+', ' ')) or nil
end

-- { id, path, mtime, cwd, title, first, has } for one chat's meta.json
function store.read(path)
  local meta = decode(read_file(path) or '')
  if not meta or meta.isSubagent then return nil end
  local st = uv.fs_stat(path)
  local ms = tonumber(meta.updatedAtMs) or tonumber(meta.createdAtMs)
  local info = {
    id = vim.fn.fnamemodify(path, ':h:t'), path = path, cwd = meta.cwd, has = meta.hasConversation == true,
    mtime = ms and math.floor(ms / 1000) or (st and st.mtime.sec) or 0,
    -- 'New Agent' is the placeholder before Cursor names a chat
    title = type(meta.title) == 'string' and meta.title ~= 'New Agent' and meta.title or nil,
  }
  if info.cwd then info.first = first_prompt(store.transcript(info.id, info.cwd)) end
  return info
end

-- Every chat's meta.json with its mtime (cheap: one stat each).
local function metas()
  local root, all = store.config_dir() .. '/chats', {}
  for hash, kind in vim.fs.dir(root) do
    if kind == 'directory' then
      for id, k in vim.fs.dir(root .. '/' .. hash) do
        local p = root .. '/' .. hash .. '/' .. id .. '/meta.json'
        local st = k == 'directory' and uv.fs_stat(p)
        if st then all[#all + 1] = { path = p, mtime = st.mtime.sec } end
      end
    end
  end
  return all
end

-- Recent chats that have a conversation, newest first.
-- opts: { limit = 20, cwd (only this project) }
function store.list(opts)
  opts = opts or {}
  local all, out = metas(), {}
  table.sort(all, function(a, b) return a.mtime > b.mtime end)
  for _, x in ipairs(all) do
    local info = store.read(x.path)
    if info and info.has and info.cwd and (not opts.cwd or info.cwd == opts.cwd) then out[#out + 1] = info end
    if #out >= (opts.limit or 20) then break end
  end
  return out
end

-- The chat's meta.json, or nil. A chat with no conversation yet can't be
-- brought back with anything in it.
function store.find(id)
  local root = store.config_dir() .. '/chats'
  for hash, kind in vim.fs.dir(root) do
    local p = root .. '/' .. hash .. '/' .. id .. '/meta.json'
    if kind == 'directory' and uv.fs_stat(p) then
      local info = store.read(p)
      return info and info.has and p or nil
    end
  end
  return nil
end

-- Is a cursor-agent process (ours from before a restart, or the user's own)
-- running this chat? Best effort: one launched with this id. The CLI keeps
-- `cursor-agent` as argv[0] ('/opt/homebrew/bin/cursor-agent --disable-sigusr1
-- ... index.js --resume <id> --plugin-dir .../ultraprompt'), so the program
-- name is what counts: Neovim, shells and our launcher can carry the id too.
function store.in_use(id)
  local r = vim.system({ 'ps', '-A', '-o', 'command=' }, { text = true }):wait(2000)
  for line in ((r and r.stdout) or ''):gmatch('[^\n]+') do
    local launched = line:find('--resume ' .. id, 1, true) or line:find('--resume=' .. id, 1, true)
      or line:find('--new-session-id ' .. id, 1, true) or line:find('--new-session-id=' .. id, 1, true)
    local prog = vim.fs.basename(line:match('^%S+') or '')
    if launched and (prog == 'cursor-agent' or (prog == 'node' and line:find('cursor-agent', 1, true))) then
      return true
    end
  end
  return false
end

-- ---- watching the transcript (prompts and turn ends) ------------------------------
--
-- The CLI writes one JSON line per message ({role, message}) and, when a turn
-- ends, {"type":"turn_ended","status":...}. It doesn't only append: at times
-- (a resumed chat's first prompt, some new turns) it rewrites the whole file
-- from its store, and a turn_ended line lasts only until the next rewrite.
-- So lines are counted, not just bytes: w.msgs message lines, and w.ends
-- turn_ended lines after the last of them, have been reported. w.offset is
-- where the w.at-th message line ends; reading resumes there (turn_ended lines
-- after it are read again, and skipped by count). If the byte before it is no
-- longer a line end, the file was rewritten some other way: count from the
-- top. We poll its size twice a second.

M.POLL_MS = 500
M._watch = {}   -- session id -> { path, cwd, offset, at, msgs, ends, size, timer, t0, seen, asking }
M._hooked = {}  -- session ids whose own beforeSubmitPrompt / stop hooks fire

local function emit(sid, kind, raw, src)
  local events = require('up.events')
  events.emit({ src = src or 'transcript', sid = sid, agent = M.name, kind = kind, raw = raw, d = events.slim_hook(raw) })
end

local TURN_END = { success = 'Stop', error = 'StopFailure', aborted = 'Interrupt' }

-- Bus events for one transcript line.
function M.transcript_events(d)
  if d.role == 'user' then
    local prompt = prompt_text(d)
    return prompt and { { kind = 'UserPromptSubmit', raw = { prompt = prompt } } } or {}
  end
  if d.type == 'turn_ended' then
    local kind = TURN_END[d.status] or 'Stop'
    return { { kind = kind, raw = { reason = d.status, error = d.error } } }
  end
  return {}
end

-- Read what changed; quiet: just learn where the file is (nothing reported).
local function read_new(w, sid, quiet)
  local st = uv.fs_stat(w.path)
  if not st or st.size == w.size then return end
  local f = io.open(w.path, 'r')
  if not f then return end
  local from, m, k = w.offset, w.at, 0
  if from > 0 then
    f:seek('set', from - 1)
    if f:read(1) ~= '\n' then from, m = 0, 0 end
  end
  f:seek('set', from)
  local text = f:read('*a') or ''
  f:close()
  w.size = st.size
  local report = not quiet and not M._hooked[sid]
  -- complete lines only: a half-written last line is read again next time
  for line, after in text:gmatch('([^\n]*)\n()') do
    local d = decode(line)
    local new = false
    if d and d.type == 'turn_ended' then
      k = k + 1
      new = m > w.msgs or (m == w.msgs and k > w.ends)
    elseif d and d.role then
      m, k = m + 1, 0
      w.offset, w.at = from + after - 1, m
      new = m > w.msgs
    end
    if new and report then
      for _, e in ipairs(M.transcript_events(d)) do emit(sid, e.kind, e.raw) end
    end
  end
  -- never lower the counts (a rewrite caught half-way would report it all again)
  if m > w.msgs then w.msgs, w.ends = m, k
  elseif m == w.msgs then w.ends = math.max(w.ends, k) end
end

-- The last lines with something on them: early in a chat Cursor draws at the
-- top of the terminal and everything below is blank.
M.SCREEN_LINES = 25
local function bottom_of(buf)
  local n = vim.api.nvim_buf_line_count(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, math.max(0, n - 200), n, false)
  while #lines > 0 and not lines[#lines]:find('%S') do lines[#lines] = nil end
  return vim.list_slice(lines, math.max(1, #lines - M.SCREEN_LINES + 1))
end

local function shows(lines, text)
  for _, l in ipairs(lines) do if l:find(text, 1, true) then return true end end
  return false
end

-- /new-chat moves the same process to another chat, with a transcript of its
-- own, and no hook says so: the next turn's hooks even still name the old one.
-- What tells is the input box, back to its empty-chat text. From then on the
-- first new transcript in this project is ours, unless another session here
-- is on it. (Only after that sign: a Cursor you run elsewhere in the same
-- folder makes transcripts too, and those are none of our business.)
M.BOX = { new = 'Plan, search, build anything', talking = 'Add a follow-up' }
local function chat_of(path) return path:match('([^/]+)%.jsonl$') end
local function chats_beside(path)
  local dir, out = vim.fs.dirname(vim.fs.dirname(path)), {}
  for id, kind in vim.fs.dir(dir) do
    if kind == 'directory' then out[id] = dir .. '/' .. id .. '/' .. id .. '.jsonl' end
  end
  return out
end

local function to_chat(sid, w, path)
  local left = w.left or {}
  left[chat_of(w.path)] = true
  -- nothing of it was reported yet: count from the top
  M.watch({ id = sid, cwd = w.cwd }, path, { msgs = 0, ends = 0, seen = w.seen, left = left })
  require('up.telemetry').on_conversation(sid, chat_of(path))
end

local function watch_for_new_chat(w, sid, lines)
  if shows(lines, M.BOX.talking) then w.talked = true end
  if w.talked and shows(lines, M.BOX.new) then
    w.talked, w.before = false, chats_beside(w.path)
  end
  if not w.before then return end
  local taken, found = {}, {}
  for _, other in pairs(M._watch) do taken[other.path] = true end
  for id, path in pairs(chats_beside(w.path)) do
    if not w.before[id] and not taken[path] and uv.fs_stat(path) then found[#found + 1] = path end
  end
  if #found == 1 then to_chat(sid, w, found[1]) end
end

-- An approval question at the bottom of the session's terminal: it waits for
-- you. Reported once per question, for the tool call that asked.
local function read_screen(w, sid, s)
  local buf = s and s.buf
  if not buf or not vim.api.nvim_buf_is_valid(buf) then return end
  local lines = bottom_of(buf)
  watch_for_new_chat(w, sid, lines)
  local asking = M.asking(lines)
  if asking and not w.asking then
    local open = M._open[sid] or {}
    local call = open[#open] or {}
    emit(sid, 'PermissionRequest', { tool_name = call.tool_name, tool_input = call.tool_input, tool_use_id = call.tool_use_id }, 'screen')
  end
  -- gone for two looks in a row (one could be a half-drawn screen): you answered
  if w.asking and not asking and not w.maybe_answered then
    w.maybe_answered = true
    return
  end
  if w.asking and not asking then emit(sid, 'PermissionAnswered', {}, 'screen') end
  w.asking, w.maybe_answered = asking, false
end

-- The live session (nil: gone, or never showed up). Stops the watch then.
local function alive(w, sid)
  local sessions = package.loaded['up.sessions']
  local s = sessions and sessions.by_id[sid]
  if s then w.seen = true end
  if w.seen then return s ~= nil and not s.exited and s or nil end
  return uv.now() - w.t0 < 10000 and {} or nil
end

-- Follow session s's transcript from its current end (a resumed chat's old
-- turns aren't replayed). s = { id, cwd }; path overrides where it is.
-- moved: the watch it replaces (same session, the file is elsewhere): what it
-- reported isn't reported again.
function M.watch(s, path, moved)
  if not s.id or not s.cwd then return end
  M.unwatch(s.id)
  path = path or store.transcript(s.id, s.cwd)
  local w = { path = path, cwd = s.cwd, offset = 0, at = 0, msgs = 0, ends = 0, t0 = uv.now(), timer = uv.new_timer() }
  if moved then
    w.msgs, w.ends, w.seen, w.left = moved.msgs, moved.ends, moved.seen, moved.left
  else
    read_new(w, s.id, true)
  end
  M._watch[s.id] = w
  w.timer:start(M.POLL_MS, M.POLL_MS, vim.schedule_wrap(function()
    if M._watch[s.id] ~= w then return end
    local live = alive(w, s.id)
    if not live then return M.unwatch(s.id) end
    read_new(w, s.id)
    read_screen(w, s.id, live)
  end))
end

function M.unwatch(sid)
  local w = M._watch[sid]
  if not w then return end
  M._watch[sid] = nil
  if not w.timer:is_closing() then w.timer:stop(); w.timer:close() end
end

-- ---- hooks -> Claude Code's vocabulary --------------------------------------------

-- Cursor tool name -> Claude Code's ('Write' is decided per call: see below).
M.TOOLS = {
  Shell = 'Bash', Read = 'Read', Grep = 'Grep', List = 'Glob', Glob = 'Glob', Delete = 'Delete',
  Fetch = 'WebFetch', WebFetch = 'WebFetch', WebSearch = 'WebSearch', Task = 'Task', task = 'Task',
  updateTodos = 'TodoWrite', askQuestion = 'AskUserQuestion', createPlan = 'ExitPlanMode',
}

M._calls = {}  -- session id -> tool_use_id -> Claude tool name
M._edits = {}  -- session id -> file_path -> structuredPatch, from afterFileEdit
M._open = {}   -- session id -> PreToolUse raws not finished yet, oldest first (what an approval is about)

local function per(t, sid)
  t[sid] = t[sid] or {}
  return t[sid]
end

local function input_of(p)
  local input = p.tool_input
  if type(input) == 'string' then input = decode(input) end
  return type(input) == 'table' and input or {}
end

-- Shell calls carry cwd = '' (the workspace); others carry none.
local function abs(path, p)
  if path:sub(1, 1) == '/' then return path end
  local base = p.cwd ~= '' and p.cwd or (type(p.workspace_roots) == 'table' and p.workspace_roots[1]) or vim.fn.getcwd()
  return base .. '/' .. path
end

-- Cursor writes every edit as a whole file (its Write tool). A file that
-- isn't there yet is Claude's Write; anything else is an Edit.
local function tool_of(p, sid)
  local name, input = p.tool_name or '?', input_of(p)
  local known = p.tool_use_id and per(M._calls, sid)[p.tool_use_id]
  if known then return known end
  if name == 'Write' then
    return input.file_path and not uv.fs_stat(abs(input.file_path, p)) and 'Write' or 'Edit'
  end
  local mcp = name:match('^MCP:(.+)$')
  if mcp then return 'mcp__' .. (p.mcp_server_name or 'mcp') .. '__' .. mcp end
  return M.TOOLS[name] or name
end

-- Claude's field names: Grep and Glob take `path`.
local function claude_input(name, input)
  local out = vim.deepcopy(input)
  if (name == 'Grep' or name == 'Glob') and out.file_path then out.path, out.file_path = out.file_path, nil end
  out.content = nil -- a whole file's text; the diff comes from afterFileEdit
  return out
end

local lines_of = util.lines_of

-- afterFileEdit's edits ({old_string, new_string} per changed hunk) as a
-- structuredPatch: the removed lines as '-', the added ones as '+'.
function M.patch(edits)
  local hunks = {}
  for _, e in ipairs(type(edits) == 'table' and edits or {}) do
    local lines = {}
    for _, l in ipairs(lines_of(e.old_string)) do lines[#lines + 1] = '-' .. l end
    for _, l in ipairs(lines_of(e.new_string)) do lines[#lines + 1] = '+' .. l end
    hunks[#hunks + 1] = { lines = lines }
  end
  return hunks
end

-- A shell call's result: { output, exitCode } (a JSON string or a table).
local function shell_result(out)
  if type(out) == 'string' then out = decode(out) or { output = out } end
  return type(out) == 'table' and out or {}
end

local function tool_event(kind, p, sid)
  local name = tool_of(p, sid)
  local input = input_of(p)
  local raw = { tool_name = name, tool_input = claude_input(name, input), tool_use_id = p.tool_use_id,
    duration_ms = tonumber(p.duration) or tonumber(p.duration_ms) }
  if kind == 'PreToolUse' then
    if p.tool_use_id then per(M._calls, sid)[p.tool_use_id] = name end
    table.insert(per(M._open, sid), raw)
    return { { kind = kind, raw = raw } }
  end
  if p.tool_use_id then per(M._calls, sid)[p.tool_use_id] = nil end
  local open = per(M._open, sid)
  for i = #open, 1, -1 do
    if open[i].tool_use_id == p.tool_use_id then table.remove(open, i) end
  end
  if kind == 'PostToolUseFailure' then
    raw.error, raw.is_interrupt = p.error_message, p.is_interrupt
    return { { kind = kind, raw = raw } }
  end
  if name == 'Bash' then
    -- Cursor reports a non-zero exit as postToolUseFailure (error_message =
    -- its stderr); an exitCode in a postToolUse is checked all the same
    local res = shell_result(p.tool_output)
    raw.tool_response = { stdout = res.output, exit_code = res.exitCode }
    local code = tonumber(res.exitCode)
    if code and code ~= 0 then
      raw.error = 'exit code ' .. code
      return { { kind = 'PostToolUseFailure', raw = raw } }
    end
  elseif input.file_path and (name == 'Write' or name == 'Edit') then
    local edits = per(M._edits, sid)
    local hunks = edits[input.file_path]
    edits[input.file_path] = nil
    if hunks then raw.tool_response = { structuredPatch = hunks } end
  end
  return { { kind = kind, raw = raw } }
end

local STOP = { completed = 'Stop', error = 'StopFailure', aborted = 'Interrupt' }

local H = {}
H.sessionStart = function(p) return { { kind = 'SessionStart', raw = { model = p.model, source = 'startup' } } } end
H.beforeSubmitPrompt = function(p, sid)
  M._hooked[sid] = true
  return { { kind = 'UserPromptSubmit', raw = { prompt = p.prompt } } }
end
H.preToolUse = function(p, sid) return tool_event('PreToolUse', p, sid) end
H.postToolUse = function(p, sid) return tool_event('PostToolUse', p, sid) end
H.postToolUseFailure = function(p, sid) return tool_event('PostToolUseFailure', p, sid) end
-- comes just before the Write's postToolUse: keep its diff for it
H.afterFileEdit = function(p, sid)
  if p.file_path then per(M._edits, sid)[p.file_path] = M.patch(p.edits) end
  return {}
end
H.subagentStart = function(p) return { { kind = 'SubagentStart', raw = { agent_type = p.subagent_type } } } end
H.subagentStop = function(p) return { { kind = 'SubagentStop', raw = { agent_type = p.subagent_type } } } end
H.preCompact = function(p) return { { kind = 'PreCompact', raw = { trigger = p.trigger } } } end
-- tokens first, so they count toward the turn that is ending
H.stop = function(p, sid)
  M._hooked[sid] = true
  local out = {}
  if p.input_tokens or p.output_tokens then
    out[1] = { kind = 'api_request', raw = { model = p.model, input_tokens = p.input_tokens, output_tokens = p.output_tokens,
      cache_read_tokens = p.cache_read_tokens, cache_creation_tokens = p.cache_write_tokens } }
  end
  out[#out + 1] = { kind = STOP[p.status] or 'Stop', raw = { reason = p.status } }
  return out
end
H.sessionEnd = function(_, sid)
  M.unwatch(sid)
  M._calls[sid], M._edits[sid], M._hooked[sid], M._open[sid] = nil, nil, nil, nil
  return { { kind = 'SessionEnd', raw = {} } }
end

function M.normalize(p, req)
  if type(p) ~= 'table' then return {} end
  local headers = req and req.headers or {}
  local sid = headers['x-up-session'] or p.session_id or '?'
  -- most hooks name the transcript; trust that over our guess
  local w = M._watch[sid]
  -- (not a subagent's own, and not a chat this session already left)
  local path = p.transcript_path
  if w and type(path) == 'string' and path ~= w.path and chat_of(path) and not path:find('/subagents/', 1, true) then
    if chat_of(path) == chat_of(w.path) then M.watch({ id = sid, cwd = w.cwd }, path, w)
    elseif not (w.left and w.left[chat_of(path)]) then to_chat(sid, w, path) end
  end
  local fn = H[p.hook_event_name or headers['x-up-event']]
  return fn and fn(p, sid) or {}
end

-- ---- what's on screen -------------------------------------------------------------

-- Cursor's approval questions (from its UI; 'Run this command?' seen live,
-- under the command and above its "(y)" / "(esc or n)" choices).
M.PROMPTS = {
  'Run this command?', 'Run this command outside the sandbox?', 'Delete this file?', 'Read this file?',
  'Allow this web fetch?', 'Allow this web search?',
  'Tell the agent what to do instead', -- the box after you say no: still your turn
}

-- Is one of them in these (last few) screen lines?
function M.asking(lines)
  for _, q in ipairs(M.PROMPTS) do if shows(lines, q) then return true end end
  return false
end

-- Its desktop notification, caught as an OSC sequence (TermRequest): events.
-- 'Cursor needs your input' is an approval; 'Cursor is waiting for you' a
-- finished turn (the transcript reports that already).
function M.osc(seq)
  local msg = seq:match('^\27?%]?9;(.*)') or seq:match('^\27?%]?777;notify;[^;]*;(.*)')
  if not msg and seq:match('^\27?%]?99;') and seq:find('p=body', 1, true) then
    local ok, text = pcall(vim.base64.decode, seq:match(';([^;]*)$') or '')
    msg = ok and text or nil
  end
  if msg and msg:find('needs your input', 1, true) then
    return { { kind = 'Notification', raw = { notification_type = 'permission_prompt', message = msg } } }
  end
  return {}
end

return M
