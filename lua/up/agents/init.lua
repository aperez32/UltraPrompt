-- Agents (harnesses): the coding-agent CLIs ULTRAPROMPT runs in its terminals.
--
-- Everything that depends on one particular CLI lives in its adapter
-- (lua/up/agents/<name>.lua), so the rest of the app (sessions, telemetry,
-- stats, the game layer) never asks "is this Claude Code?".
--
-- An adapter is a table:
--
--   name       'claude': saved in the workspace, the key for :UpNew <name>
--   label      'Claude Code': for people
--   bin        the executable, e.g. 'claude'
--   command(s, opts) -> argv
--              starts the CLI for session s = { id, cwd, resume (bool) }.
--              opts.bin / opts.args come from the caller (tests, :UpNew)
--   env(s) -> table
--              extra environment for this session only: where to send hooks
--              and OpenTelemetry. The user's own config is never touched.
--   probe()    optional: learn things about the installed CLI in the background
--              (e.g. its version, to know which hook events it has)
--   normalize(payload, req) -> { event, ... }
--              optional: hooks this CLI POSTs to /hook/<name> become events on
--              the bus. Events use Claude Code's hook vocabulary (kind =
--              'PreToolUse', d.tool_name = 'Bash', ...), the de facto standard
--              most CLIs copy, so up.stats and the game layer work unchanged.
--              The session is our id, sent by the hook shim as `x-up-session`
--              (from $UP_SESSION), since most CLIs pick their own ids.
--   store      optional: the CLI's own saved sessions, for :UpResume and for
--              bringing sessions back after a restart / Alt-c:
--                list(opts) -> { info }   newest first; info = { id, cwd, mtime, title, first }
--                find(id) -> path|nil     is there anything to resume?
--                in_use(id) -> bool       is another process running it?
--
-- Claude Code chooses neither: we pick its session id (`--session-id`) and its
-- hooks POST to /hook with that id inside, so it needs no normalize().

local M = { order = {}, by_name = {} }
M.DEFAULT = 'claude'

function M.register(a)
  assert(a.name and a.command, 'an agent needs a name and a command')
  a.label = a.label or a.name
  a.bin = a.bin or a.name
  if not M.by_name[a.name] then M.order[#M.order + 1] = a.name end
  M.by_name[a.name] = a
  -- the server may be up already: listen for its hooks too
  local tel = package.loaded['up.telemetry']
  if tel then tel.add_agent(a) end
  return a
end

-- The adapter by name (nil: the default one). Unknown names -> nil.
function M.get(name)
  return M.by_name[name or M.DEFAULT]
end

-- The adapter running session s (nil for plain programs: fake agents, tests).
function M.of(s)
  return s and s.agent and M.by_name[s.agent] or nil
end

-- Is its executable on PATH?
function M.available(a)
  if type(a) == 'string' then a = M.get(a) end
  if not a then return false end
  if a.available then return a.available() end
  return vim.fn.executable(a.bin) == 1
end

-- Adapters in registration order.
function M.all()
  local out = {}
  for _, n in ipairs(M.order) do out[#out + 1] = M.by_name[n] end
  return out
end

-- Adapters that keep sessions we can resume.
function M.with_store()
  return vim.tbl_filter(function(a) return a.store ~= nil end, M.all())
end

-- Adapters whose CLI is installed (on PATH right now), registration order.
function M.installed()
  return vim.tbl_filter(M.available, M.all())
end

-- ---- choosing the agent for a new session ------------------------------------
--
-- Alt-n asks which installed agent to start, unless you picked "don't ask
-- again": then it starts the one you opened last. Kept between launches in
-- stdpath('state')/agents.json as { last = 'codex', ask = false }.

local prefs
local function prefs_path() return vim.fn.stdpath('state') .. '/agents.json' end

function M.prefs()
  if not prefs then
    prefs = { ask = true }
    local f = io.open(prefs_path(), 'r')
    if f then
      local ok, d = pcall(vim.json.decode, f:read('*a'))
      f:close()
      if ok and type(d) == 'table' then prefs = vim.tbl_extend('force', prefs, d) end
    end
  end
  return prefs
end

local function save_prefs()
  vim.fn.mkdir(vim.fn.fnamemodify(prefs_path(), ':h'), 'p')
  local f = io.open(prefs_path(), 'w')
  if f then f:write(vim.json.encode(M.prefs())); f:close() end
end

-- The agent you opened last (sessions.new calls this).
function M.remember(name)
  local p = M.prefs()
  if p.last ~= name then p.last = name; save_prefs() end
end

-- Whether Alt-n asks (false after "don't ask again").
function M.set_ask(on)
  M.prefs().ask = on and true or false
  save_prefs()
end

-- What "don't ask again" opens: the agent you opened last if it's still
-- installed, otherwise the first installed one.
function M.preferred(list)
  list = list or M.installed()
  for _, a in ipairs(list) do
    if a.name == M.prefs().last then return a end
  end
  return list[1]
end

-- Pick the agent for a new session, then cb(name). opts.ask: ask even after
-- "don't ask again". opts.extra: more choices, { label, run, top } (the
-- startup screen adds last time's sessions and the demo), opts.row (where the
-- menu opens), opts.prompt, opts.on_cancel. Nothing installed
-- and no extras: says so, cb isn't called.
function M.choose(cb, opts)
  opts = opts or {}
  local list = M.installed()
  local extra = opts.extra or {}
  if #list == 0 and #extra == 0 then
    local bins = vim.tbl_map(function(a) return a.bin end, M.all())
    vim.notify('ultraprompt: no agent CLI found on PATH (' .. table.concat(bins, ', ') .. ')', vim.log.levels.ERROR)
    return
  end
  local pref = M.preferred(list)
  if pref and ((#list == 1 and #extra == 0) or (not opts.ask and not M.prefs().ask)) then return cb(pref.name) end
  -- extras on top, the agent you used last, the rest in their usual order,
  -- "don't ask again", then extras for the bottom
  local items = {}
  for _, x in ipairs(extra) do if x.top then items[#items + 1] = x end end
  if pref then items[#items + 1] = pref end
  for _, a in ipairs(list) do
    if a ~= pref then items[#items + 1] = a end
  end
  if pref then items[#items + 1] = { never = true } end
  for _, x in ipairs(extra) do if not x.top then items[#items + 1] = x end end
  local prompt = opts.prompt or 'Start which agent?'
  if #list == 0 then prompt = 'No agent CLI installed yet (ultraprompt doctor shows how). ' .. prompt end
  vim.ui.select(items, {
    prompt = prompt,
    row = opts.row, -- the startup screen opens it under the title
    format_item = function(it)
      if it.never then return "Don't ask again (always " .. pref.label .. ')' end
      if it.run then return it.label end
      return it.label .. (it.name == M.prefs().last and '  · last used' or '')
    end,
  }, function(choice)
    if not choice then return opts.on_cancel and opts.on_cancel() end
    if opts.on_pick then opts.on_pick() end
    if choice.run then return choice.run() end
    if choice.never then
      M.set_ask(false)
      local banner = package.loaded['up.banner']
      if banner then banner.toast('new sessions: ' .. pref.label .. ' · Alt-Shift-n or :UpAgent to choose', { kind = 'info', ms = 4000 }) end
      return cb(pref.name)
    end
    cb(choice.name)
  end)
end

-- Built-in adapters, in picker order. Ones whose module isn't there (yet)
-- are skipped.
for _, name in ipairs({ 'claude', 'copilot', 'codex', 'cursor', 'antigravity' }) do
  local ok, a = pcall(require, 'up.agents.' .. name)
  if ok then M.register(a)
  elseif not tostring(a):find("module 'up.agents." .. name .. "' not found", 1, true) then
    vim.notify('ultraprompt: agent ' .. name .. ' failed to load: ' .. tostring(a), vim.log.levels.WARN)
  end
end

return M
