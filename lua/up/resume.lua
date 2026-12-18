-- Resume an existing agent session inside ULTRAPROMPT (e.g. `claude --resume`),
-- with our hooks, telemetry and sidebar card like any session we start.
--
-- Each agent that keeps sessions has a `store` in its adapter (up.agents):
-- where its sessions live, how to read one, whether another process has it
-- open. This module is the picker and the opening on top of those. The
-- stores are read only when you ask (the picker, :UpResume, Alt-c, a
-- restart), and nothing leaves the machine.

local uv = vim.uv
local agents = require('up.agents')
local M = {}

local function tag(info, a)
  info.agent = info.agent or a.name
  return info
end

-- Recent sessions of every agent (or opts.agent), newest first.
-- opts: { limit = 20, cwd (only this project), agent }
function M.list(opts)
  opts = opts or {}
  local out = {}
  for _, a in ipairs(agents.with_store()) do
    if not opts.agent or opts.agent == a.name then
      for _, info in ipairs(a.store.list(opts)) do out[#out + 1] = tag(info, a) end
    end
  end
  table.sort(out, function(x, y) return x.mtime > y.mtime end)
  for i = (opts.limit or 20) + 1, #out do out[i] = nil end
  return out
end

local function ago(sec)
  local d = os.time() - sec
  if d < 90 then return 'just now' end
  if d < 3600 then return math.floor(d / 60) .. 'm ago' end
  if d < 86400 then return math.floor(d / 3600) .. 'h ago' end
  return math.floor(d / 86400) .. 'd ago'
end

function M.label(info)
  local what = info.title or info.first or '(no prompt yet)'
  if vim.fn.strchars(what) > 70 then what = vim.fn.strcharpart(what, 0, 69) .. '…' end
  local line = string.format('%-9s %-16s %s', ago(info.mtime), vim.fn.fnamemodify(info.cwd, ':t'), what)
  -- name the agent once there is more than one to tell apart
  if #agents.with_store() > 1 then line = string.format('%-12s %s', agents.get(info.agent).label, line) end
  return line
end

local function store_of(agent)
  local a = agents.get(agent)
  return a and a.store or nil
end

-- Is some other process already running this session? (two writers on one
-- session would interleave)
function M.in_use(id, agent)
  local st = store_of(agent)
  return st ~= nil and st.in_use ~= nil and st.in_use(id)
end

-- Anything saved for this session id, or nil. A session that never got a
-- prompt usually has nothing to resume.
function M.find(id, agent)
  local st = store_of(agent)
  return st and st.find(id) or nil
end

-- Open a session in ULTRAPROMPT. info: { id, cwd, title, agent }
function M.open(info)
  local sessions = require('up.sessions')
  local a = agents.get(info.agent)
  local open = sessions.on_conversation(info.id)
  if open then
    -- open already, maybe in another window: go there
    local _, wi = require('up.windows').of_session(open.id)
    if wi then require('up.windows').switch(wi) end
    if sessions.index(open) then sessions.switch(sessions.index(open)) end
    return open
  end
  if not a then
    vim.notify('ultraprompt: unknown agent ' .. tostring(info.agent), vim.log.levels.ERROR)
    return nil
  end
  -- (a card that started on it but has moved on still has the id on its command line)
  if not sessions.by_id[info.id] and M.in_use(info.id, a.name) then
    vim.notify(string.format('ultraprompt: that session is still open in another %s process; close it there first', a.bin), vim.log.levels.ERROR)
    return nil
  end
  if not info.cwd or not uv.fs_stat(info.cwd) then
    vim.notify('ultraprompt: the project folder for this session is gone: ' .. tostring(info.cwd), vim.log.levels.ERROR)
    return nil
  end
  local name = info.title or vim.fn.fnamemodify(info.cwd, ':t')
  if vim.fn.strchars(name) > 24 then name = vim.fn.strcharpart(name, 0, 23) .. '…' end
  sessions.open_sidebar()
  return sessions.new({ agent = a.name, resume = info.id, cwd = info.cwd, name = name })
end

-- :UpResume [id|last]
function M.command(arg)
  arg = vim.trim(arg or '')
  if arg ~= '' and arg ~= 'last' then
    for _, a in ipairs(agents.with_store()) do
      local path = a.store.find(arg)
      local info = path and a.store.read and a.store.read(path)
      if info then return M.open(tag(info, a)) end
    end
    vim.notify('ultraprompt: no saved session ' .. arg, vim.log.levels.ERROR)
    return
  end
  local list = M.list({ limit = 20 })
  if #list == 0 then vim.notify('ultraprompt: no saved agent sessions found', vim.log.levels.WARN) return end
  if arg == 'last' then return M.open(list[1]) end
  vim.ui.select(list, { prompt = 'Resume which session?', format_item = M.label }, function(choice)
    if choice then M.open(choice) end
  end)
end

return M
