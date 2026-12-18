-- Alerts: when a session finishes, fails, or needs you. A toast + sound in
-- the app, and a macOS notification when the terminal isn't focused.

local events = require('up.events')
local stats = require('up.stats')
local banner = require('up.banner')
local sound = require('up.sound')
local M = { focused = true, last = {} }

-- A session's name; one in another window gets that window's name too
-- ("blog › api").
local function name_of(sid)
  for _, s in ipairs(require('up.sessions').list) do
    if s.id == sid then return s.name end
  end
  for _, x in ipairs(require('up.windows').all_sessions()) do
    if x.s.id == sid then return x.w.name .. ' › ' .. x.s.name end
  end
  return 'session'
end

local function is_current(sid)
  local cur = require('up.sessions').current()
  return cur and cur.id == sid
end

local function clock(ms)
  local s = math.floor((ms or 0) / 1000)
  return s < 60 and (s .. 's') or string.format('%dm%02ds', math.floor(s / 60), s % 60)
end

-- macOS notification (only when the terminal is in the background)
function M.os_notify(title, text)
  if M.focused or vim.fn.has('mac') == 0 or vim.env.UP_MUTE == '1' then return end
  local esc = function(s) return (s:gsub('\\', '\\\\'):gsub('"', '\\"')) end
  pcall(vim.system, { 'osascript', '-e', string.format('display notification "%s" with title "%s"', esc(text), esc(title)) }, { detach = true })
end

-- one alert per session per kind within `gap` ms
local function throttle(sid, kind, gap)
  local key = (sid or '') .. kind
  local now = vim.uv.now()
  if M.last[key] and now - M.last[key] < gap then return false end
  M.last[key] = now
  return true
end

function M.setup()
  if M._setup then return end
  M._setup = true
  vim.api.nvim_create_autocmd('FocusGained', { callback = function() M.focused = true end })
  vim.api.nvim_create_autocmd('FocusLost', { callback = function() M.focused = false end })

  events.on('up.turn_done', function(e)
    local name = name_of(e.sid)
    local t = e.d or {}
    local parts = { '✓ ' .. name .. ' done', clock(t.ms) }
    if (t.added or 0) + (t.removed or 0) > 0 then parts[#parts + 1] = string.format('+%d −%d', t.added, t.removed) end
    if (t.tools or 0) > 0 then parts[#parts + 1] = t.tools .. ' tools' end
    if (t.cost or 0) > 0 then parts[#parts + 1] = string.format('$%.3f', t.cost) end
    local msg = table.concat(parts, ' · ')
    if is_current(e.sid) and M.focused then
      -- you watched it happen: mark seen right away
      local rec = stats.sessions[e.sid]
      if rec then vim.defer_fn(function() if rec.state == 'done' then stats.set_state(rec, 'idle') end end, 1500) end
      return
    end
    banner.toast(msg, { kind = 'done' })
    sound.play('coin')
    M.os_notify('ULTRAPROMPT', msg)
  end)

  events.on('up.turn_failed', function(e)
    local msg = '✗ ' .. name_of(e.sid) .. ' failed' .. (e.d.error and (': ' .. tostring(e.d.error)) or '')
    banner.toast(msg, { kind = 'alert', ms = 6000 })
    sound.play('zap')
    M.os_notify('ULTRAPROMPT', msg)
  end)

  events.on('up.state', function(e)
    if e.d.state ~= 'waiting' or not throttle(e.sid, 'waiting', 8000) then return end
    local rec = stats.sessions[e.sid]
    local msg = '‼ ' .. name_of(e.sid) .. ' needs you' .. (rec and rec.waiting_for and (': ' .. rec.waiting_for) or '')
    banner.toast(msg, { kind = 'alert', ms = 6000 })
    sound.play('alarm')
    M.os_notify('ULTRAPROMPT', msg)
  end)
end

return M
