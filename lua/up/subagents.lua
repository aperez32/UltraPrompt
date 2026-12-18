-- Subagents per session, for the expandable list under each sidebar card.
--
-- Fed only by the event bus. Every adapter reports SubagentStart/Stop, with
-- different detail: Claude Code and Copilot send agent_id and agent_type,
-- Cursor only the type, Antigravity nothing on stop. So a stop finds its
-- subagent by id, else by type, else the oldest one still running.
--
-- What the subagent was asked to do comes from the parent's Task/Agent tool
-- call just before it (tool_input.description / subagent_type), matched in
-- order by type. Tool calls made inside a subagent carry its agent_id (Claude
-- Code), which gives each one a tool count and its latest tool.
--
-- Finished subagents stay listed until the session's next prompt, so the list
-- is about the current turn. Kept in memory only.

local events = require('up.events')
local uv = vim.uv
local M = { by_sid = {}, open = {}, pending = {} }
M.MAX = 12 -- per session: older finished ones drop off first

local SPAWN = { Task = true, Agent = true }

local function list(sid)
  M.by_sid[sid] = M.by_sid[sid] or {}
  return M.by_sid[sid]
end

-- Subagents of a session, oldest first: { id, type, desc, state ('running' |
-- 'done' | 'failed'), t0, t1, tools, last }
function M.of(sid) return M.by_sid[sid] or {} end

function M.counts(sid)
  local n, running = 0, 0
  for _, a in ipairs(M.of(sid)) do
    n = n + 1
    if a.state == 'running' then running = running + 1 end
  end
  return n, running
end

function M.any_running()
  for sid in pairs(M.by_sid) do
    local _, r = M.counts(sid)
    if r > 0 then return true end
  end
  return false
end

-- ---- expanding --------------------------------------------------------------------

function M.is_open(sid) return M.open[sid] == true end

function M.toggle(sid)
  if not sid then return end
  M.open[sid] = not M.open[sid] or nil
  events.emit({ src = 'up', sid = sid, kind = 'up.subagents_toggle', d = { open = M.open[sid] == true } })
end

-- ---- tracking ---------------------------------------------------------------------

local function find(sid, raw)
  local l = M.of(sid)
  local id, ty = raw.agent_id or raw.agentId, raw.agent_type or raw.agentType
  if id then
    for _, a in ipairs(l) do if a.id == id then return a end end
  end
  for _, a in ipairs(l) do
    if a.state == 'running' and ty and a.type == ty then return a end
  end
  for _, a in ipairs(l) do
    if a.state == 'running' then return a end
  end
end

local function trim(l)
  while #l > M.MAX do
    local drop
    for i, a in ipairs(l) do if a.state ~= 'running' then drop = i; break end end
    table.remove(l, drop or 1)
  end
end

local function on_spawn_call(e)
  local raw = e.raw or {}
  if not SPAWN[raw.tool_name] or not e.sid then return end
  local inp = type(raw.tool_input) == 'table' and raw.tool_input or {}
  local q = M.pending[e.sid] or {}
  M.pending[e.sid] = q
  q[#q + 1] = { type = inp.subagent_type, desc = inp.description or inp.prompt }
  if #q > 20 then table.remove(q, 1) end
end

-- the description queued for a subagent of this type (or the oldest one)
local function take_desc(sid, ty)
  local q = M.pending[sid]
  if not q or #q == 0 then return nil end
  for i, p in ipairs(q) do
    if ty and p.type == ty then return table.remove(q, i).desc end
  end
  return table.remove(q, 1).desc
end

local function on_start(e)
  if not e.sid then return end
  local raw = e.raw or {}
  local ty = raw.agent_type or raw.agentType
  local l = list(e.sid)
  l[#l + 1] = { id = raw.agent_id or raw.agentId, type = ty or 'subagent', desc = take_desc(e.sid, ty),
    state = 'running', t0 = uv.now(), tools = 0 }
  trim(l)
end

local function on_stop(e, failed)
  if not e.sid then return end
  local a = find(e.sid, e.raw or {})
  if a and a.state == 'running' then
    a.state = failed and 'failed' or 'done'
    a.t1 = uv.now()
  end
end

-- a tool call made inside a subagent (its payload names the subagent)
local function on_tool(e)
  local raw = e.raw or {}
  local id = raw.agent_id or raw.agentId
  if not id or not e.sid then return end
  for _, a in ipairs(M.of(e.sid)) do
    if a.id == id then
      if e.kind ~= 'PreToolUse' then a.tools = a.tools + 1 end
      a.last = raw.tool_name
      return
    end
  end
end

-- a new prompt: forget what finished in earlier turns
local function on_prompt(e)
  local l = M.by_sid[e.sid]
  if not l then return end
  for i = #l, 1, -1 do
    if l[i].state ~= 'running' then table.remove(l, i) end
  end
end

-- the session is gone: nothing of it runs any more
local function on_end(e)
  for _, a in ipairs(M.of(e.sid)) do
    if a.state == 'running' then a.state = 'done'; a.t1 = uv.now() end
  end
end

function M.setup()
  if M._setup then return end
  M._setup = true
  events.on('PreToolUse', function(e) on_spawn_call(e); on_tool(e) end)
  events.on('PostToolUse', on_tool)
  events.on('PostToolUseFailure', on_tool)
  events.on('SubagentStart', on_start)
  events.on('SubagentStop', function(e) on_stop(e, false) end)
  events.on('UserPromptSubmit', on_prompt)
  events.on('SessionEnd', on_end)
  events.on('up.session_list', function(e)
    -- closed sessions: drop their lists
    if e.d and e.d.closed then
      local live = {}
      for _, s in ipairs(require('up.sessions').list) do live[s.id] = true end
      for sid in pairs(M.by_sid) do if not live[sid] then M.by_sid[sid], M.open[sid], M.pending[sid] = nil, nil, nil end end
    end
  end)
end

return M
