-- XP and levels (TACTICS.md #9, endowed progress). Everything you and your
-- agents do earns XP: prompts, tool calls (failures still earn a little),
-- finished turns, lines written, and every notable event the game layer
-- fires. A live combo multiplies it. Event bonuses pay full the first time
-- each day, then 1/2, 1/3, ... so steady work is what levels you, not
-- farming one rule. Levels come fast at first and slow down hard; titles
-- climb a ladder. A fresh player starts with the bar 20% full.
--
-- Pace (roughly 2-3k XP an hour of real play): LV 2 in a couple of
-- minutes, LV 5 after about an hour, LV 10 over a weekend, LV 20 around
-- 60 hours, LV 50 is a joke you are not meant to reach.
--
-- Emits: up.xp { amount, reason, xp, level }, up.level { level, title,
-- prev_level, new_title (only when the title changed) }.

local events = require('up.events')
local uv = vim.uv
local M = {}

M.START = 0.2 -- a fresh bar starts this full
M.TITLES = {
  { 1, 'Prompt Intern' }, { 2, 'Junior Vibe Coder' }, { 3, 'Tab-Complete Enjoyer' }, { 4, 'Copy-Paste Artisan' },
  { 5, 'Prompt Engineer' }, { 6, 'Senior Prompt Engineer' }, { 7, 'Staff Vibe Engineer' },
  { 8, 'Principal Hallucination Wrangler' }, { 9, 'Distinguished Token Burner' }, { 10, '10x Vibe Lord' },
  { 12, 'Agent Whisperer' }, { 15, 'Context Window Shopper' }, { 20, 'Weekend Project Legend' },
  { 25, 'Ship-It Shaman' }, { 30, 'AGI (Almost Got It)' }, { 40, 'Abandoner of a Thousand Repos' },
  { 50, 'Touched Grass Once' },
}
-- XP for rules the game layer fires (anything else: DEFAULT_RULE)
M.RULE_XP = {
  commit = 50, push = 75, pr_opened = 150, red_to_green = 40, first_try = 60, flawless = 80, high_score = 200,
  triple_kill = 100, double_kill = 40, big_turn = 40, marathon = 60, monster_diff = 80, huge_edit = 40,
  swarm = 40, memory_wipe = 30, combo_5 = 50, combo_8 = 80, combo_13 = 150, combo_21 = 300, all_clear = 30,
  speedrun = 20, plan_ready = 15, tilt = 5, rage_prompt = 1, lazy_prompt = 1,
  -- leveling must not pay XP (it fed itself: every level up paid toward the next)
  level_up = 0, promoted = 0, daemon_level = 0,
  -- things that just happen while agents run, not things you did
  surge = 2, ctx_50 = 5, ctx_75 = 5, ctx_90 = 5,
  -- you, in the app: easy to do on purpose, so they pay little
  channel_surfing = 2, switch_frenzy = 3, cant_decide = 3, pacing = 3, zapping = 4, spin_cycle = 4, centrifuge = 5, vertigo = 10, send_now = 3, ping_pong = 3, grand_tour = 10,
  watched_pot = 2, staring_contest = 3, fast_fingers = 5, keyboard_warrior = 20, hunt_and_peck = 2,
  esc_spam = 1, second_thoughts = 1, back_at_desk = 5, still_there = 0, commitment_issues = 1,
}
M.DEFAULT_RULE = 15
-- reasons paid at a flat rate every time; any other reason is a game rule and diminishes
M.FLAT = { prompt = true, tool = true, turn = true, combo = true, achievement = true, test = true }

-- XP to go from level L to L + 1
function M.need(L) return math.floor(120 * L ^ 1.8 + 0.5) end

local ROMAN = { 'I', 'II', 'III', 'IV', 'V', 'VI', 'VII', 'VIII', 'IX', 'X' }
function M.title(L)
  local t, at = M.TITLES[1][2], 1
  for _, x in ipairs(M.TITLES) do if x[1] <= L then t, at = x[2], x[1] end end
  if L > at then t = t .. ' ' .. (ROMAN[L - at + 1] or tostring(L - at + 1)) end
  return t
end

-- ---- state (saved next to the telemetry) -------------------------------------------------

local function fresh() return { level = 1, xp = math.floor(M.need(1) * M.START), total = 0, days = {}, fired = {} } end
local function path() return events.dir() .. '/xp.json' end
function M.state()
  if not M._s then
    M._s = fresh()
    local f = io.open(path(), 'r')
    if f then
      local ok, d = pcall(vim.json.decode, f:read('*a'))
      f:close()
      if ok and type(d) == 'table' and d.level then M._s = vim.tbl_extend('force', fresh(), d) end
    end
  end
  return M._s
end
local save_timer
local function save()
  if M._nosave or require('up.stats').persist == false then return end
  if save_timer then return end
  save_timer = uv.new_timer()
  save_timer:start(2000, 0, vim.schedule_wrap(function()
    save_timer:close()
    save_timer = nil
    local f = io.open(path(), 'w')
    if f then f:write(vim.json.encode(M.state())); f:close() end
  end))
end

-- A throwaway progression (demos): level 1, bar at 20%, never saved.
function M.sandbox(on)
  if on then
    M._real = M._real or M.state()
    M._s = fresh()
    M._nosave = true
  else
    if M._real then M._s, M._real = M._real, nil end
    M._nosave = false
  end
end

function M.today()
  local s = M.state()
  return s.days[os.date('%Y-%m-%d')] or 0
end

-- fraction of the current level done
function M.progress()
  local s = M.state()
  return s.xp / M.need(s.level)
end

-- Give XP. The live combo multiplies it (+10% per step).
function M.award(amount, reason, sid)
  if not amount or amount <= 0 then return 0 end
  local s = M.state()
  local day = os.date('%Y-%m-%d')
  if not M.FLAT[reason] then
    -- nth time this rule paid today: 1/n of the bonus
    if s.fired.day ~= day then s.fired = { day = day } end
    local n = (s.fired[reason] or 0) + 1
    s.fired[reason] = n
    amount = amount / n
  end
  local combo = require('up.combo')
  if combo.active() and combo.state.n > 1 then amount = amount * (1 + 0.1 * combo.state.n) end
  amount = math.floor(amount + 0.5)
  if amount <= 0 then return 0 end
  s.xp, s.total = s.xp + amount, s.total + amount
  s.days[day] = (s.days[day] or 0) + amount
  local keys = vim.tbl_keys(s.days)
  if #keys > 60 then table.sort(keys); s.days[keys[1]] = nil end
  M.last_gain = uv.now()
  events.emit({ src = 'up', sid = sid, kind = 'up.xp', d = { amount = amount, reason = reason, xp = s.xp, level = s.level } })
  while s.xp >= M.need(s.level) do
    s.xp = s.xp - M.need(s.level)
    local prev = s.level
    s.level = s.level + 1
    local t0, t1 = M.title(prev), M.title(s.level)
    local base = function(t) return (t:gsub(' [IVX]+$', '')) end
    M.last_level = uv.now()
    events.emit({ src = 'up', kind = 'up.level', d = { level = s.level, prev_level = prev, title = t1,
      new_title = base(t0) ~= base(t1) and t1 or nil } })
  end
  save()
  return amount
end

function M.setup()
  if M._setup then return end
  M._setup = true
  events.on('UserPromptSubmit', function(e) M.award(5, 'prompt', e.sid) end)
  events.on('up.tool', function(e)
    local d = e.d
    local amount = d.ok and 2 or 1
    if d.diff then amount = amount + math.min(20, math.floor((d.diff.added + d.diff.removed) / 10)) end
    if d.test and d.ok then amount = amount + 5 end
    M.award(amount, 'tool', e.sid)
  end)
  events.on('up.turn_done', function(e) M.award(10 + math.min(20, (e.d or {}).tools or 0), 'turn', e.sid) end)
  events.on('up.combo_end', function(e) M.award(math.floor((e.d.score or 0) / 100), 'combo', nil) end)
end

return M
