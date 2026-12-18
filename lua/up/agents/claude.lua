-- Claude Code adapter: the real interactive `claude`, wired to our telemetry.
--
--   hooks   HTTP hooks (`--settings`) POST every event to our local server.
--           Answered with an empty 200 = no decision, so they never change
--           Claude's behavior. Left out on purpose: WorktreeCreate/Remove (a
--           hook *replaces* git worktree handling), MessageDisplay (Claude
--           waits on it before showing text), Elicitation*, ConfigChange,
--           UserPromptExpansion, PreSkillShellCommand, PreModelSwitch.
--   otel    Claude Code's OpenTelemetry (env for our sessions only) exports
--           metrics and events as OTLP/HTTP JSON to the same server.
--   status  the status-line command posts its JSON (context window, cost,
--           rate limits) and shows whatever we answer.
--   store   transcripts in ~/.claude/projects/<dir>/<id>.jsonl, resumed with
--           `claude --resume <id>` (the id stays the same).
--
-- We choose each session's id (`--session-id`), but /resume and /clear move
-- the same process to another one. So hooks and the status line also send the
-- card's id (x-up-session, from $UP_SESSION); up.telemetry files by that.

local uv = vim.uv
local M = { name = 'claude', label = 'Claude Code', bin = 'claude' }

M.EVENTS = {
  'SessionStart', 'Setup', 'InstructionsLoaded', 'UserPromptSubmit', 'PreToolUse', 'PermissionRequest',
  'PostToolUse', 'PostToolUseFailure', 'PostToolBatch', 'PermissionDenied', 'Notification',
  'SubagentStart', 'SubagentStop', 'TaskCreated', 'TaskCompleted', 'Stop', 'StopFailure',
  'TeammateIdle', 'CwdChanged', 'FileChanged', 'DirectoryAdded', 'PreCompact', 'PostCompact',
  'PostModelSwitch', 'SessionEnd',
}
-- events that need a newer Claude Code than some installs have
M.SINCE = { Interrupt = '2.1.335' }
local TOOL_EVENTS = { PreToolUse = true, PostToolUse = true, PostToolUseFailure = true, PermissionRequest = true, PermissionDenied = true }
-- Events that only accept command hooks: post with curl in the background
-- (async, output discarded, so nothing reaches Claude's context).
local COMMAND_ONLY = { SessionStart = true, Setup = true }

-- If ULTRAPROMPT itself was started from inside a Claude Code session, don't
-- let that session's markers leak into ours (they turn off transcript saving
-- and hand out its messaging socket).
M.INHERITED = {
  'CLAUDECODE', 'CLAUDE_PID', 'CLAUDE_EFFORT', 'CLAUDE_CODE_ENTRYPOINT', 'CLAUDE_CODE_EXECPATH',
  'CLAUDE_CODE_SESSION_ID', 'CLAUDE_CODE_CHILD_SESSION', 'CLAUDE_CODE_SESSION_ATTENDED',
  'CLAUDE_CODE_MESSAGING_SOCKET', 'CLAUDE_CODE_MESSAGING_TOKEN', 'CLAUDE_CODE_CHILD_NOTES_DIR',
}

local function vcmp(a, b)
  local x, y = vim.split(a, '.', { plain = true }), vim.split(b, '.', { plain = true })
  for i = 1, 3 do
    local p, q = tonumber(x[i]) or 0, tonumber(y[i]) or 0
    if p ~= q then return p < q and -1 or 1 end
  end
  return 0
end

-- ---- version --------------------------------------------------------------------

-- Installed Claude Code version, probed in the background at startup
-- (nil: not known yet, false: couldn't tell).
M._version = nil
function M.probe()
  pcall(vim.system, { M.bin, '--version' }, { text = true }, function(r)
    M._version = r and r.stdout and r.stdout:match('(%d+%.%d+%.%d+)') or false
  end)
end

-- The same, synchronously (with a timeout).
function M.version(bin)
  if M._version == nil then
    local ok, res = pcall(function() return vim.system({ bin or M.bin, '--version' }, { text = true }):wait(5000) end)
    M._version = ok and res and res.stdout and res.stdout:match('(%d+%.%d+%.%d+)') or false
  end
  return M._version or nil
end

-- ---- launching ---------------------------------------------------------------------

function M.event_list(version)
  local list = vim.list_extend({}, M.EVENTS)
  for ev, since in pairs(M.SINCE) do
    if version and vcmp(version, since) >= 0 then list[#list + 1] = ev end
  end
  return list
end

-- JSON for `claude --settings`.
function M.settings(version)
  local server = require('up.server')
  require('up.telemetry').start()
  local hooks = {}
  local post = string.format(
    [[curl -s --max-time 3 -H "x-up-token: $UP_TOKEN" -H "x-up-session: $UP_SESSION" --data-binary @- %s >/dev/null 2>&1 || true]], server.url('/hook'))
  for _, ev in ipairs(M.event_list(version)) do
    local hook = COMMAND_ONLY[ev] and { type = 'command', command = post, async = true, timeout = 5 } or {
      type = 'http', url = server.url('/hook'), timeout = 3,
      headers = { ['x-up-token'] = '$UP_TOKEN', ['x-up-session'] = '$UP_SESSION' },
      allowedEnvVars = { 'UP_TOKEN', 'UP_SESSION' },
    }
    local entry = { hooks = { hook } }
    if TOOL_EVENTS[ev] then entry.matcher = '*' end
    hooks[ev] = { entry }
  end
  local status = string.format(
    [[curl -s --max-time 2 -H "x-up-token: $UP_TOKEN" -H "x-up-session: $UP_SESSION" --data-binary @- %s 2>/dev/null || true]], server.url('/status'))
  return vim.json.encode({ hooks = hooks, statusLine = { type = 'command', command = status, padding = 0 } })
end

function M.command(s, opts)
  opts = opts or {}
  local cmd = { opts.bin or M.bin, s.resume and '--resume' or '--session-id', s.id, '--settings', M.settings(M._version or nil) }
  vim.list_extend(cmd, opts.args or {})
  local unset = {}
  for _, k in ipairs(M.INHERITED) do
    if vim.env[k] then vim.list_extend(unset, { '-u', k }) end
  end
  if #unset > 0 then cmd = vim.list_extend(vim.list_extend({ 'env' }, unset), cmd) end
  return cmd
end

-- claudecode.nvim's IDE server, when it runs (set by up.setup_claudecode).
M.ide_env = nil

function M.env()
  local env = { CLAUDE_CODE_ENABLE_TELEMETRY = '1' }
  local ide = M.ide_env and M.ide_env() or nil
  if ide then env = vim.tbl_extend('keep', env, ide) end
  return env
end

-- ---- the transcript store (resume) -------------------------------------------------
--
-- For the picker we read only the head of each file (its cwd and first prompt)
-- and its tail (the latest title Claude gave it), so big transcripts stay cheap.
-- Only when you open the picker or continue your own sessions.

local store = {}
M.store = store

function store.root() return (vim.env.CLAUDE_CONFIG_DIR or (vim.env.HOME .. '/.claude')) .. '/projects' end

local function decode(line)
  local ok, d = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
  return ok and type(d) == 'table' and d or nil
end

local function text_of(content)
  if type(content) == 'string' then return content end
  if type(content) == 'table' then
    for _, b in ipairs(content) do
      if type(b) == 'table' and b.type == 'text' and type(b.text) == 'string' then return b.text end
    end
  end
  return nil
end

-- { id, path, mtime, cwd, title, first } for one transcript
function store.read(path)
  local st = uv.fs_stat(path)
  if not st then return nil end
  local info = { id = vim.fn.fnamemodify(path, ':t:r'), path = path, mtime = st.mtime.sec, size = st.size }
  local f = io.open(path, 'r')
  if not f then return nil end
  local n = 0
  for line in f:lines() do
    n = n + 1
    if n > 200 or (info.cwd and info.first) then break end
    local d = decode(line)
    if d then
      info.cwd = info.cwd or d.cwd
      if d.type == 'user' and not info.first and not d.isMeta and type(d.message) == 'table' then
        local t = text_of(d.message.content)
        -- skip command wrappers and system reminders
        if t and not t:match('^%s*<') then info.first = vim.trim(t:gsub('%s+', ' ')) end
      end
    end
  end
  -- the latest title is near the end
  f:seek('end', -math.min(info.size, 262144))
  local tail = f:read('*a') or ''
  f:close()
  for line in tail:gmatch('[^\n]+') do
    if line:find('"type":"custom%-title"') or line:find('"type":"ai%-title"') then
      local d = decode(line)
      if d then info.title = d.customTitle or d.aiTitle or d.title or info.title end
    end
  end
  return info
end

-- Recent sessions, newest first. opts: { limit = 20, cwd (only this project) }
function store.list(opts)
  opts = opts or {}
  local root, all = store.root(), {}
  for dir, kind in vim.fs.dir(root) do
    if kind == 'directory' then
      for name, k in vim.fs.dir(root .. '/' .. dir) do
        if k == 'file' and name:match('^%x+%-%x+%-%x+%-%x+%-%x+%.jsonl$') then
          local p = root .. '/' .. dir .. '/' .. name
          local st = uv.fs_stat(p)
          if st then all[#all + 1] = { path = p, mtime = st.mtime.sec } end
        end
      end
    end
  end
  table.sort(all, function(a, b) return a.mtime > b.mtime end)
  local out = {}
  for _, x in ipairs(all) do
    local info = store.read(x.path)
    if info and info.cwd and (not opts.cwd or info.cwd == opts.cwd) then out[#out + 1] = info end
    if #out >= (opts.limit or 20) then break end
  end
  return out
end

-- The transcript of a session id, or nil. A session that never got a prompt
-- has none, and `claude --resume` can't bring it back.
function store.find(id)
  local root = store.root()
  for dir, kind in vim.fs.dir(root) do
    local p = root .. '/' .. dir .. '/' .. id .. '.jsonl'
    if kind == 'directory' and uv.fs_stat(p) then return p end
  end
  return nil
end

-- Is some other claude process already running this session? (two writers
-- on one transcript would interleave). Best effort: a claude command line
-- launching this id (`--resume <id>` / `--session-id <id>`). A session
-- started as plain `claude` can't be told apart this way.
function store.in_use(id)
  local r = vim.system({ 'ps', '-A', '-o', 'command=' }, { text = true }):wait(2000)
  for line in ((r and r.stdout) or ''):gmatch('[^\n]+') do
    -- a claude process with this id; not ULTRAPROMPT's own launcher or Neovim,
    -- whose command lines can carry the id too (`ultraprompt --resume <id>`)
    local launched = line:find('--resume ' .. id, 1, true) or line:find('--session-id ' .. id, 1, true) or line:find('-r ' .. id, 1, true)
    if launched and line:find('%f[%w]claude%f[%W]') and not line:find('ultraprompt', 1, true)
      and not line:find('nvim', 1, true) and not line:find('sh -c', 1, true) then
      return true
    end
  end
  return false
end

return M
