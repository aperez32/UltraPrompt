-- Which metric is moving the most right now, overall and per session.
--
-- Every second we sample the counters. A metric's heat is how much it grew
-- in the last 10 seconds compared with its own normal 10-second growth (a
-- slow moving average), with a floor per metric so a first blip doesn't
-- count as a surge. The hottest metric (heat >= HOT) flashes wherever it is
-- shown; a big jump emits `up.surge`.

local events = require('up.events')
local uv = vim.uv
local M = { scopes = {} }

M.WINDOW = 10   -- seconds
M.MEMORY = 120  -- seconds of history in the "normal pace" average
M.HOT = 1.5     -- heat needed to count as the hottest
M.SURGE = 3     -- heat that emits up.surge (overall scope only)
M.SURGE_GAP = 30000

local function n(x)
  if x >= 1e6 then return string.format('%.1fM', x / 1e6) end
  if x >= 1e4 then return string.format('%.1fk', x / 1e3) end
  return tostring(math.floor(x + 0.5))
end
local function secs(ms) return string.format('%.0fs', ms / 1000) end

-- key, label, floor (minimum "normal" 10s growth), value from a bucket (+ live session record)
M.METRICS = {
  { key = 'tokens', label = 'tokens', floor = 100000, get = function(b) return b.tok_in + b.tok_out + b.tok_cache_read + b.tok_cache_write end, fmt = n },
  { key = 'cost', label = 'cost', floor = 0.05, get = function(b) return b.cost end, fmt = function(x) return string.format('$%.3f', x) end },
  { key = 'tools', label = 'tool calls', floor = 4, get = function(b) return b.tools end, fmt = n },
  { key = 'fails', label = 'failures', floor = 1, get = function(b) return b.tool_fail end, fmt = n },
  { key = 'lines', label = 'lines changed', floor = 30, get = function(b) return b.added + b.removed end, fmt = n },
  { key = 'files', label = 'files touched', floor = 2, get = function(b) return b.files end, fmt = n },
  { key = 'prompts', label = 'prompts', floor = 1, get = function(b) return b.prompts end, fmt = n },
  { key = 'api', label = 'API calls', floor = 3, get = function(b) return b.api end, fmt = n },
  { key = 'tests', label = 'test runs', floor = 1, get = function(b) return b.tests end, fmt = n },
  { key = 'wait', label = 'waiting on you', floor = 10000, get = function(b) return b.perm_wait_ms end, fmt = secs },
  { key = 'subagents', label = 'subagents', floor = 1, get = function(b) return b.subagents end, fmt = n },
  { key = 'ctx', label = 'context', floor = 5, get = function(_, rec) return rec and rec.ctx or nil end, fmt = function(x) return string.format('%d%%', math.floor(x + 0.5)) end },
}
M.BY_KEY = {}
for _, m in ipairs(M.METRICS) do M.BY_KEY[m.key] = m end

-- Feed one sample for a scope. values: { key = number }. t: seconds.
function M.feed(scope, values, t)
  local s = M.scopes[scope]
  if not s then s = { hist = {}, avg = {}, heat = {}, delta = {} }; M.scopes[scope] = s end
  table.insert(s.hist, { t = t, v = values })
  while #s.hist > 1 and s.hist[2].t <= t - M.WINDOW do table.remove(s.hist, 1) end
  local old = s.hist[1]
  local span = t - old.t
  local best
  for _, m in ipairs(M.METRICS) do
    local k = m.key
    local now, before = values[k], old.v[k]
    local d = (now and before) and (now - before) or 0
    if d < 0 then d = 0 end -- day rollover, session reset
    if span < M.WINDOW * 0.5 then d = 0 end -- not enough history yet
    local avg = s.avg[k] or 0
    local heat = d / math.max(avg, m.floor)
    s.avg[k] = avg + (d - avg) / M.MEMORY
    s.heat[k], s.delta[k] = heat, d
    if heat >= M.HOT and (not best or heat > best.heat) then
      best = { key = k, label = m.label, delta = d, heat = heat, text = '+' .. m.fmt(d) }
    end
  end
  s.top = best
  return best
end

-- { key, label, delta, heat, text } or nil
function M.top(scope)
  local s = M.scopes[scope]
  return s and s.top or nil
end

function M.sample()
  local stats = require('up.stats')
  local t = uv.now() / 1000
  local function values(b, rec)
    local v = {}
    for _, m in ipairs(M.METRICS) do v[m.key] = m.get(b, rec) end
    return v
  end
  local prev = M.top('today')
  local top = M.feed('today', values(stats.today()), t)
  for sid, rec in pairs(stats.sessions) do M.feed(sid, values(rec.b, rec), t) end
  -- a new surge overall
  if top and top.heat >= M.SURGE and (not prev or prev.key ~= top.key or prev.heat < M.SURGE)
    and uv.now() - (M.last_surge or -1e9) >= M.SURGE_GAP then
    M.last_surge = uv.now()
    events.emit({ src = 'up', kind = 'up.surge', d = { key = top.key, label = top.label, heat = top.heat, text = top.text } })
  end
end

-- flashing highlight for the hottest number (alternates every frame)
local function define_hl()
  vim.api.nvim_set_hl(0, 'UpHotA', { fg = '#000000', bg = '#ffd000', bold = true })
  vim.api.nvim_set_hl(0, 'UpHotB', { fg = '#ff3b5c', bg = '#2a0d10', bold = true })
end
define_hl()
vim.api.nvim_create_autocmd('ColorScheme', { callback = define_hl })
function M.flash_hl(frame) return frame % 2 == 0 and 'UpHotA' or 'UpHotB' end

function M.setup()
  if M.loop then return end
  M.loop = require('up.anim').every(1000, function() M.sample() end)
end

return M
