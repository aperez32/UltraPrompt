-- The human: what you do in ULTRAPROMPT itself (EVENTS.md G and K), turned
-- into events for the game layer to pair with effects. Session switching,
-- typing speed, Esc and backspace mashing, walking away and coming back,
-- idling while agents work, closing a session right after opening it.
--
-- Keys are counted, never kept: the key hook only looks at what kind of key
-- it was (a character, Esc, Ctrl-C, Backspace, Enter) and when. Only the
-- derived events below reach the event log, with no key content in them.
--
-- Emits:
--   up.switch        { from, to, n (switches in this burst), gap }
--   up.queued        { n }  a prompt sent while the agent works (it waits in line)
--   up.send_now      { queued, tool }  Ctrl-Enter forced the queued prompt(s) in
--   up.switch_frenzy { n, step }  n switches in one burst, at each FRENZY step
--                    (a burst lasts while switches come within BURST_GAP)
--   up.ping_pong     { n, a, b }  bouncing between the same two sessions
--   up.grand_tour    { n }        every open session (3+) visited within TOUR_MS
--   up.watched_pot   { n }        kept switching to an agent that is still working
--   up.typing        { wpm, chars } a prompt typed into a session and sent
--   up.esc_spam      { n }        Esc / Ctrl-C mashed
--   up.backspace     { n }        a long run of backspaces
--   up.away          { ms, done } the terminal is focused again after a while
--   up.idle          { ms, busy } no keys for IDLE_MS while agents work
--   up.churn         { name, ms } a session closed right after it opened

local events = require('up.events')
local uv = vim.uv
local api = vim.api
local M = {}

M.BURST_GAP = 3000         -- a switch burst lasts while switches come this close
M.FRENZY = { 5, 10, 20, 35, 50, 70, 95, 120 } -- rewards up the ladder, one burst
M.PONG_GAP = 3000          -- max gap between bounces
M.PONG = 6                 -- bounces per ping-pong event
M.TOUR_MS = 8000
M.WATCH = 4                -- switches to one working agent in its turn
M.ESC, M.ESC_MS = 4, 2000
M.BACKSPACE = 20
M.MIN_CHARS, M.MIN_TYPE_MS = 20, 2000 -- shorter prompts don't get a speed
M.MAX_WPM = 250            -- faster than this is a paste, not typing
M.IDLE_MS = 300000
M.AWAY_MS = 120000
M.CHURN_MS = 15000

local function emit(kind, d, sid) events.emit({ src = 'up', sid = sid, kind = kind, d = d }) end
-- from inside the key hook: emit after it returns
local function emit_later(kind, d, sid) vim.schedule(function() emit(kind, d, sid) end) end

local function busy_sid(sid)
  local rec = sid and require('up.stats').sessions[sid]
  return rec and rec.state == 'busy'
end

-- ---- switching ------------------------------------------------------------------------

local last_switch     -- ms
local burst = 0       -- switches in this burst
local frenzy = 0      -- FRENZY steps already fired in this burst
local pong = { n = 0 }
local tour = {}       -- sid -> last visit (ms)
local watch = {}      -- sid -> switches to it while it worked this turn
local typing          -- forward: reset on switch

-- Forget the current switch burst (tests).
function M.calm() last_switch, burst, frenzy = nil, 0, 0 end

-- A switch you made (keys), from one session id to another.
function M.switched(from, to)
  if not to or from == to then return end
  local t = uv.now()
  local gap = last_switch and t - last_switch or nil
  if not gap or gap > M.BURST_GAP then burst, frenzy = 0, 0 end -- calm again: the next burst starts over
  last_switch = t
  burst = burst + 1
  local n = burst
  typing.reset()
  emit('up.switch', { from = from, to = to, n = n, gap = gap }, to)

  local step = M.FRENZY[frenzy + 1]
  if step and n >= step then
    frenzy = frenzy + 1
    emit('up.switch_frenzy', { n = n, step = frenzy })
  end

  -- ping-pong: the same pair, back and forth, quickly
  local same = (pong.a == from and pong.b == to) or (pong.a == to and pong.b == from)
  if same and gap and gap <= M.PONG_GAP then pong.n = pong.n + 1 else pong = { a = from, b = to, n = 1 } end
  if pong.n % M.PONG == 0 then emit('up.ping_pong', { n = pong.n, a = pong.a, b = pong.b }) end

  -- grand tour: every open session (3+) seen within TOUR_MS
  if from then tour[from] = tour[from] or t end
  tour[to] = t
  local open, seen = 0, 0
  for _, s in ipairs(require('up.sessions').list) do
    if not s.exited then
      open = open + 1
      if tour[s.id] and t - tour[s.id] <= M.TOUR_MS then seen = seen + 1 end
    end
  end
  if open >= 3 and seen == open then
    tour = {}
    emit('up.grand_tour', { n = open })
  end

  -- a watched pot: checking on the same working agent again and again
  if busy_sid(to) then
    watch[to] = (watch[to] or 0) + 1
    if watch[to] == M.WATCH or watch[to] == M.WATCH * 3 then emit('up.watched_pot', { n = watch[to] }, to) end
  end
end

-- ---- keys -----------------------------------------------------------------------------

M.last_key = uv.now()
local idle_fired = false
local esc = {}
local bs_run = 0
typing = { chars = 0, ms = 0, last = 0 }
function typing.reset() typing.chars, typing.ms, typing.last = 0, 0, 0 end

local BS = { [vim.keycode('<BS>')] = true, ['\127'] = true, ['\8'] = true }

-- typing into a session's terminal (what reaches Claude)
local function in_session()
  return api.nvim_get_mode().mode == 't' and vim.b.up_session ~= nil
end

-- prompts queued per session: Enter on a typed prompt while its agent works
local queued = {}
M.queued = queued
local CTRL_CR = vim.keycode('<C-CR>')

local function on_key(_, typed)
  if typed == nil or typed == '' then return end -- keys from mappings, not your hands
  local t = uv.now()
  M.last_key = t
  idle_fired = false

  -- Ctrl-Enter: SEND NOW, forcing the queued prompt(s) in (only if there are any)
  if typed == CTRL_CR then
    if in_session() then
      local sid = vim.b.up_session
      if (queued[sid] or 0) > 0 then
        local rec = require('up.stats').sessions[sid]
        emit_later('up.send_now', { queued = queued[sid], tool = rec and rec.tool and rec.tool.name }, sid)
        queued[sid] = 0
      end
    end
    typing.reset()
    return
  end

  -- Esc / Ctrl-C mashing
  if typed == '\27' or typed == '\3' then
    while #esc > 0 and t - esc[1] > M.ESC_MS do table.remove(esc, 1) end
    esc[#esc + 1] = t
    if #esc >= M.ESC then
      emit_later('up.esc_spam', { n = #esc })
      esc = {}
    end
  end

  -- a long run of backspaces
  if BS[typed] then
    bs_run = bs_run + 1
    if bs_run == M.BACKSPACE then emit_later('up.backspace', { n = bs_run }) end
    return
  end
  bs_run = 0

  if typed == '\r' then
    -- a prompt sent while the agent is still working waits in its queue
    if in_session() and typing.chars > 0 then
      local sid = vim.b.up_session
      local rec = require('up.stats').sessions[sid]
      if rec and rec.state == 'busy' then
        queued[sid] = (queued[sid] or 0) + 1
        emit_later('up.queued', { n = queued[sid] }, sid)
      end
    end
    if in_session() and typing.chars >= M.MIN_CHARS and typing.ms >= M.MIN_TYPE_MS then
      local wpm = math.floor(typing.chars / 5 / (typing.ms / 60000) + 0.5)
      if wpm <= M.MAX_WPM then emit_later('up.typing', { wpm = wpm, chars = typing.chars }, vim.b.up_session) end
    end
    typing.reset()
    return
  end

  -- one printable character (not a special key, which starts with 0x80)
  local b = typed:byte(1)
  if #typed <= 4 and b >= 32 and b ~= 127 and b ~= 0x80 and in_session() then
    -- active typing time: pauses count for at most 1.5s
    if typing.chars > 0 then typing.ms = typing.ms + math.min(t - typing.last, 1500) end
    typing.chars = typing.chars + 1
    typing.last = t
  end
end

-- ---- focus, idling, churn -----------------------------------------------------------------

local away_at, done_away = nil, 0
-- the terminal is not focused (you are somewhere else)
function M.is_away() return away_at ~= nil end

local function check_idle()
  local t = uv.now()
  if idle_fired or t - M.last_key < M.IDLE_MS or away_at then return end
  local busy = require('up.app').busy()
  if #busy == 0 then return end
  idle_fired = true
  emit('up.idle', { ms = t - M.last_key, busy = #busy })
end
M.check_idle = check_idle

function M.focus(gained)
  local t = uv.now()
  if not gained then
    away_at, done_away = t, 0
  elseif away_at then
    local ms = t - away_at
    away_at = nil
    M.last_key = t
    if ms >= M.AWAY_MS then emit('up.away', { ms = ms, done = done_away }) end
  end
end

function M.setup()
  if M._setup then return end
  M._setup = true
  M.ns = vim.on_key(on_key, api.nvim_create_namespace('up.human'))
  api.nvim_create_autocmd('FocusLost', { callback = function() M.focus(false) end })
  api.nvim_create_autocmd('FocusGained', { callback = function() M.focus(true) end })
  -- queued prompts go through when the turn ends (or is cut short)
  for _, k in ipairs({ 'up.turn_done', 'up.turn_failed', 'up.interrupt', 'Interrupt' }) do
    events.on(k, function(e) if e.sid then queued[e.sid] = nil end end)
  end
  events.on('up.turn_done', function(e)
    watch[e.sid] = nil
    if away_at then done_away = done_away + 1 end
  end)
  events.on('up.session_list', function(e)
    local d = e.d or {}
    if d.closed and d.age and d.age < M.CHURN_MS then emit('up.churn', { name = d.closed, ms = d.age }) end
  end)
  M.timer = uv.new_timer()
  M.timer:start(15000, 15000, vim.schedule_wrap(check_idle))
end

return M
