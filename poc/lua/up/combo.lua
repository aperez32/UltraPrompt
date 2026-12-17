-- Combo meter and score (TACTICS.md #6). Each prompt you send (any session)
-- within TIMEOUT of the previous one raises the combo. Every tool call an
-- agent makes while the combo is alive scores points times the combo, and
-- failures still score a little ("+5 for trying", a loss disguised as a win).
-- The meter drains between prompts; when it runs out the combo ends and its
-- score is checked against the high score.
--
-- Emits: up.combo { n, score }, up.combo_hit { sid, pts, n }, up.combo_end
-- { n, score, hits, best_score, best_combo, record }.

local events = require('up.events')
local uv = vim.uv
local M = {}

M.TIMEOUT = 90000
M.state = { n = 0, hits = 0, score = 0, last = 0, started = 0 }

local function path() return events.dir() .. '/game.json' end
function M.records()
  if not M._rec then
    M._rec = { best_score = 0, best_combo = 0, combos = 0 }
    local f = io.open(path(), 'r')
    if f then
      local ok, d = pcall(vim.json.decode, f:read('*a'))
      f:close()
      if ok and type(d) == 'table' then M._rec = vim.tbl_extend('force', M._rec, d) end
    end
  end
  return M._rec
end
-- A throwaway scoreboard (demos): records start at zero and are never saved.
function M.sandbox(on)
  if on then
    M._real = M._real or M.records()
    M._rec = { best_score = 0, best_combo = 0, combos = 0 }
    M._nosave = true
  else
    if M._real then M._rec, M._real = M._real, nil end
    M._nosave = false
  end
end

local function save()
  if M._nosave or require('up.stats').persist == false then return end
  local f = io.open(path(), 'w')
  if f then f:write(vim.json.encode(M.records())); f:close() end
end

local function emit(kind, d, sid) events.emit({ src = 'up', sid = sid, kind = kind, d = d }) end

function M.active() return M.state.n > 0 and uv.now() - M.state.last < M.TIMEOUT end

-- fraction of the meter left (1 = just prompted)
function M.left()
  if M.state.n == 0 then return 0 end
  return math.max(0, 1 - (uv.now() - M.state.last) / M.TIMEOUT)
end

function M.finish()
  local s = M.state
  if s.n == 0 then return end
  local rec = M.records()
  local record = s.n >= 2 and s.score > rec.best_score
  if s.n >= 2 then
    rec.combos = rec.combos + 1
    if record then rec.best_score = s.score end
    rec.best_combo = math.max(rec.best_combo, s.n)
    save()
  end
  local d = { n = s.n, score = s.score, hits = s.hits, best_score = rec.best_score, best_combo = rec.best_combo, record = record }
  M.state = { n = 0, hits = 0, score = 0, last = 0, started = 0 }
  if d.n >= 2 then emit('up.combo_end', d) end
end

function M.prompt()
  local s = M.state
  local now = uv.now()
  if s.n > 0 and now - s.last >= M.TIMEOUT then M.finish(); s = M.state end
  if s.n == 0 then s.started = now end
  s.n = s.n + 1
  s.last = now
  s.score = s.score + 100 * s.n
  emit('up.combo', { n = s.n, score = s.score })
end

-- points for one tool call
function M.points(d)
  if not d.ok then return 5 end
  local pts = 10
  if d.diff then pts = pts + d.diff.added + d.diff.removed end
  if d.test then pts = pts + 50 end
  return pts
end

function M.hit(sid, d)
  if not M.active() then return end
  local s = M.state
  local pts = M.points(d) * s.n
  s.hits = s.hits + 1
  s.score = s.score + pts
  emit('up.combo_hit', { pts = pts, n = s.n, ok = d.ok }, sid)
end

function M.setup()
  if M._setup then return end
  M._setup = true
  events.on('UserPromptSubmit', function() M.prompt() end)
  events.on('up.tool', function(e) M.hit(e.sid, e.d) end)
  M.loop = require('up.anim').every(500, function()
    if M.state.n > 0 and not M.active() then M.finish() end
  end)
end

return M
