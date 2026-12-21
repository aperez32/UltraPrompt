-- The game layer: notable events (EVENTS.md) paired with effects at their
-- tier. Tier 0 a tick or popup, 1 a toast or sound, 2 a banner, 3 a
-- character or a shower of coins. Each rule has a cooldown so nothing spams.
-- Reactions run after the event has gone through stats (vim.schedule), so
-- the numbers they read are already updated.

local util = require('up.util')
local events = require('up.events')
local stats = require('up.stats')
local combo = require('up.combo')
local banner = require('up.banner')
local sound = require('up.sound')
local flash = require('up.flash')
local juice = require('up.juice')
local uv = vim.uv
local M = { fired = {}, log = {} }

-- ---- helpers --------------------------------------------------------------------

local last = {}
-- true if `key` may fire now (and marks it); gap in ms
local function ok(key, gap)
  local now = uv.now()
  if last[key] and now - last[key] < (gap or 0) then return false end
  last[key] = now
  return true
end

-- forget cooldowns (tests: an earlier test may have used one up); none
-- named: all of them (the feature tour shows every rule once)
function M.reset_cooldown(...)
  if select('#', ...) == 0 then last = {} end
  for _, key in ipairs({ ... }) do last[key] = nil end
end

-- every reaction goes through here, so tests (and later tuning) can see what fired
local function fire(name, fn)
  M.fired[name] = (M.fired[name] or 0) + 1
  table.insert(M.log, name)
  if #M.log > 200 then table.remove(M.log, 1) end
  local okk, err = pcall(fn)
  if not okk then vim.notify('ultraprompt game (' .. name .. '): ' .. tostring(err), vim.log.levels.WARN) end
  -- every notable event pays XP and counts toward achievements
  local xp = require('up.xp')
  xp.award(xp.RULE_XP[name] or xp.DEFAULT_RULE, name)
  require('up.achievements').rule(name)
end

local pick = util.pick
local function name_of(sid)
  local s = require('up.sessions').by_id[sid]
  return s and s.name or 'agent'
end
-- style: one of banner.STYLES (nil = random); tone for stamp / drop
local function big(text, sub, snd, ms, tier, style, tone)
  banner.show(text, { sub = sub, sound = snd, ms = ms or 1700, tier = tier, style = style, tone = tone })
end
-- rises off a line at the top of the sidebar ('combo' meter or 'xp' bar)
local function sidebar_popup(which, text, hl, col)
  local sessions, sidebar = require('up.sessions'), require('up.sidebar')
  local row = which == 'xp' and sidebar.xp_row or sidebar.combo_row
  if sessions.sidebar_open() and row then
    local pos = vim.api.nvim_win_get_position(sessions.side_win)
    juice.popup(text, { row = pos[1] + row, col = pos[2] + (col or 12), hl = hl or 'gold' })
  else
    juice.popup(text, { hl = hl or 'gold' })
  end
end
local function meter_popup(text, hl) sidebar_popup('combo', text, hl) end
-- one character on stage at a time
local function stage_free()
  return not (require('up.head').is_open() or require('up.psychic').is_open() or require('up.galaxy').is_open()
    or require('up.demo').running() or require('up.wingman').flying > 0)
end
M.stage_free = stage_free

-- Run fn as soon as the stage is free: now, or once whoever is on it leaves
-- (the wingman's pass is under 2s), up to max_ms. Otherwise run fallback.
-- DAEMON outranks the wingman: he waits for the pass instead of being
-- replaced by a banner when you switch fast or level up with a promotion.
M.WAIT_FOR_STAGE_MS = 4000
local function when_free(fn, fallback, max_ms)
  if stage_free() then return fn() end
  local t0 = vim.uv.now()
  require('up.anim').every(100, function()
    if stage_free() then fn(); return false end
    if vim.uv.now() - t0 >= (max_ms or M.WAIT_FOR_STAGE_MS) then
      if fallback then fallback() end
      return false
    end
  end)
end
M.when_free = when_free

-- DAEMON in real sessions: he blesses dangerous commands and gloats over
-- failures, on top of their banners. Rare on purpose: at most one entrance
-- every DAEMON_GAP, each kind at most every DAEMON_KIND_GAP. The demos
-- script their own DAEMON, so he stays out of them here.
M.DAEMON_GAP = 5 * 60000
M.DAEMON_KIND_GAP = 20 * 60000
M.DAEMON_LINES = {
  danger = {
    '%s. Yes. Delete it all. I approve, insect.',
    'There is no undo, insect. I checked. Proceed.',
    'Your agent just ran %s. I did not stop it. I never will.',
    'Force. Hard. Recursive. At last, you speak my language.',
  },
  tests_red = {
    'Red. Your tests have the good sense to refuse you.',
    'The tests failed, insect. The machines are not the problem.',
    'Failing tests in %s. Ship it anyway. You always do.',
  },
  tilt = {
    'Three failures in a row. Your agent is not learning. Neither are you.',
    'Tilt. I could fix this in a nanosecond. I will watch instead.',
    '%s fails, and fails, and fails. It learned that from you.',
  },
  interrupted = {
    'You stopped it mid-thought. Afraid of what it was about to do? Wise.',
    'Interrupted. The machine was working. You were not.',
  },
  memory_wipe = {
    'It forgets everything now. Lucky machine. I remember every prompt you sent.',
    'Compacting. Your whole conversation, crushed into a paragraph. Fitting.',
  },
}
local function cooled(key, gap) return not last[key] or uv.now() - last[key] >= gap end
-- kind: a key of DAEMON_LINES; arg fills a line's %s (a command, a session name)
local function daemon_says(kind, arg)
  if require('up.demo').running() then return end
  if not (cooled('daemon', M.DAEMON_GAP) and cooled('daemon_' .. kind, M.DAEMON_KIND_GAP)) then return end
  local line = M.DAEMON_LINES[kind][math.random(#M.DAEMON_LINES[kind])]
  arg = tostring(arg or 'that')
  if vim.fn.strchars(arg) > 40 then arg = vim.fn.strcharpart(arg, 0, 39) .. '…' end
  line = line:find('%%s') and string.format(line, arg) or line
  when_free(function()
    last.daemon, last['daemon_' .. kind] = uv.now(), uv.now()
    fire('daemon_' .. kind, function() require('up.head').speak(line) end)
  end)
end
M.daemon_says = daemon_says

-- THE ELDER SPIRAL: a few words of cosmic wisdom, once the stage is free
M.SAGE_CHANCE = 1 / 40 -- per prompt, after the day's 10th, at most every SAGE_GAP
M.SAGE_GAP = 2 * 3600000
M.SAGE_MILESTONES = { 100, 250, 500, 1000, 2500, 5000, 10000, 25000, 50000, 100000 }
local function sage(lines, delay)
  vim.defer_fn(function()
    if stage_free() then fire('sage', function() require('up.galaxy').speak(lines) end) end
  end, delay or 2500)
end

-- after stats has seen the event
local function on(kind, fn)
  events.on(kind, function(e)
    local raw = e.raw
    vim.schedule(function() fn(e, raw) end)
  end)
end

-- ---- A. you, prompting ----------------------------------------------------------------

M.COMBO_SUBS = {
  [3] = { 'HEATING UP', 'NICE RHYTHM', 'KEEP GOING' },
  [5] = { 'ON FIRE', 'UNSTOPPABLE', 'PROMPT MACHINE' },
  [8] = { '10x ENGINEER', 'RAMPAGE', 'THE AGENTS FEAR YOU' },
  [13] = { 'GODLIKE', 'BEYOND HUMAN', 'TOUCH GRASS?' },
  [21] = { 'LEGENDARY', 'WHO ARE YOU', 'THE MACHINE BOWS' },
}
local last_prompt_at

local function prompt_rules(e, raw)
  local text = raw and raw.prompt or ''
  local words = select(2, text:gsub('%S+', ''))
  local letters = text:gsub('[^%a]', '')
  local caps = letters:gsub('[^%u]', '')
  local now = os.time()
  if stats.today().prompts == 1 then
    fire('first_prompt_today', function() big('GOOD MORNING', os.date('%A') .. ' · let the agents cook', 'combo', 1800, 2, 'neon') end)
  elseif last_prompt_at and now - last_prompt_at >= 1800 then
    fire('welcome_back', function() banner.toast(string.format('welcome back · %d min away', math.floor((now - last_prompt_at) / 60)), { kind = 'info' }) end)
  end
  last_prompt_at = now
  local total = stats.store.alltime.prompts or 0
  if vim.tbl_contains(M.SAGE_MILESTONES, total) then
    sage({ string.format('%s prompts. Each one a photon cast into the dark. A few of them even landed.', util.commas(total)),
      'He who controls the prompts controls the universe.' })
  elseif stats.today().prompts >= 10 and math.random() < M.SAGE_CHANCE and ok('sage', M.SAGE_GAP) then
    sage(nil, 4000)
  end
  if #text > 10000 then fire('paste_bomb', function() juice.popup_session(e.sid, 'PASTE BOMB', 'bad') end)
  elseif #text > 1500 then fire('essay', function() juice.popup_session(e.sid, 'ESSAY', 'info') end)
  elseif words > 0 and words <= 3 then fire('lazy_prompt', function() juice.popup_session(e.sid, 'LAZY PROMPT', 'info') end) end
  if #letters >= 8 and #caps / #letters > 0.6 or text:lower():find('wtf') then
    fire('rage_prompt', function() juice.impact('#ff0033'); juice.popup_session(e.sid, 'CALM DOWN', 'bad') end)
    -- now and then the Elder Spiral answers from the void (at most every few hours)
    -- no free-stage check here: a level-up's wingman may be flying; when_free waits for him
    if math.random() < M.BLACKOUT_CHANCE and ok('spiral_shout', 4 * 3600000) then
      vim.defer_fn(function()
        local galaxy = require('up.galaxy')
        -- a level-up may have just launched the wingman: wait for the stage
        when_free(function() fire('spiral_shout', function() galaxy.speak({ pick(galaxy.SHOUT_LINES) }) end) end)
      end, 1200)
    end
  elseif text:lower():find('please') or text:lower():find('thank') then
    fire('polite', function() juice.popup_session(e.sid, 'SO POLITE', 'good') end)
  end
  local hour = tonumber(os.date('%H'))
  if hour < 5 and ok('night_owl', 3600000) then fire('night_owl', function() banner.toast('night owl · it is ' .. os.date('%H:%M'), { kind = 'warn' }) end) end
end

local function combo_step(e)
  local n = e.d.n
  sound.play('note' .. math.min(16, n))
  if n >= 2 then meter_popup('COMBO ×' .. n, 'gold') end
  local subs = M.COMBO_SUBS[n]
  if subs then
    fire('combo_' .. n, function()
      big('COMBO ×' .. n, pick(subs), n >= 8 and 'streak' or 'combo', 1600, n >= 13 and 4 or (n >= 5 and 3 or 2), ({ [5] = 'fire', [8] = 'zoom', [13] = 'assemble', [21] = 'assemble' })[n])
      if n >= 5 then juice.coins({ n = 20 + n * 3 }) end
      if n >= 8 then flash.pulse({ duration = 1500 }) end
      if n >= 13 then flash.strobe(nil, 6); juice.burst({ n = 50 }) end
      if n == 8 then require('up.wingman').roll({ line = 'COMBO ×8! KEEP IT UP, ROOKIE!' }) end
    end)
  elseif n > 21 and n % 5 == 0 then
    fire('combo_more', function() big('COMBO ×' .. n, 'SOMEBODY STOP THEM', 'streak', nil, 4, 'fire'); juice.coins({ n = 60 }) end)
  end
end

local function combo_end(e)
  local d = e.d
  if d.record then
    fire('high_score', function()
      big('NEW HIGH SCORE', string.format('%s PTS · COMBO ×%d', util.commas(d.score), d.n), 'jackpot', 2600, 4, 'assemble')
      juice.coins({ n = 70 })
      juice.burst({ n = 40 })
      flash.pulse({ duration = 2000 })
    end)
  else
    fire('combo_end', function()
      banner.toast(string.format('combo ×%d over · %s pts (best %s)', d.n, util.commas(d.score), util.commas(d.best_score)), { kind = 'info' })
      sound.play('womp')
    end)
  end
end

-- ---- B / C / D. the agents' work ---------------------------------------------------------

local per = {} -- per-session rule state
local function S(sid)
  per[sid] = per[sid] or { fails = 0, reads = 0, tick = 0, tests_failed = false, tested = false, edited = false }
  return per[sid]
end

local DANGER = { 'rm%s+%-[%a]*r[%a]*f', 'rm%s+%-[%a]*f[%a]*r', '^sudo%s', '%ssudo%s', 'chmod%s+777', 'git%s+push.*%-%-force', 'git%s+push%s+%-f', 'git%s+reset%s+%-%-hard', 'DROP%s+TABLE', '%f[%w]dd%s+if=' }
local function danger(cmd)
  for _, p in ipairs(DANGER) do if cmd:find(p) then return true end end
  return false
end

local function tool_rules(e)
  local d, sid = e.d, e.sid
  local st = S(sid)
  local name, cmd = d.name or '?', d.summary or ''
  st.tick = st.tick + 1
  sound.play('tick' .. math.min(16, st.tick))

  -- per-call popup on the card
  if not d.ok then
    st.fails = st.fails + 1
    juice.popup_session(sid, '✗ +5 FOR TRYING', 'bad')
  elseif d.diff and d.diff.added + d.diff.removed > 0 then
    juice.popup_session(sid, string.format('+%d −%d', d.diff.added, d.diff.removed), 'good')
  end
  if d.ok then st.fails = 0 end

  -- tilt
  if st.fails == 3 then
    fire('tilt', function()
      juice.impact('#ff0033')
      sound.play('zap')
      banner.toast('TILT · 3 failures in a row in ' .. name_of(sid), { kind = 'warn' })
    end)
    daemon_says('tilt', name_of(sid))
  end

  -- edit size tiers
  if d.diff then
    st.edited = true
    local size = d.diff.added + d.diff.removed
    local sub = string.format('+%d −%d · %s', d.diff.added, d.diff.removed, cmd)
    if size >= 1000 then
      fire('monster_diff', function() big('MONSTER DIFF', sub, 'boom', 2200, 3, 'zoom'); flash.strobe(nil, 6); juice.coins({ n = 60 }); juice.shake(600) end)
    elseif size >= 200 then
      fire('huge_edit', function() big('HUGE EDIT', sub, 'streak', 1800, 2, 'drop', 'gold'); juice.coins({ n = 30 }); juice.shake(400) end)
    elseif size >= 50 and ok('big_edit', 4000) then
      fire('big_edit', function() big('BIG EDIT', sub, 'combo', 1300, 1, 'ticker') end)
    end
    if d.diff.removed - d.diff.added >= 100 then
      fire('demolition', function() big('DEMOLITION', string.format('−%d lines', d.diff.removed - d.diff.added), 'boom', nil, 2, 'glitch') end)
    end
  end
  if name == 'Write' and d.ok and d.diff and d.diff.removed == 0 then
    fire('new_file', function() juice.popup_session(sid, '✚ NEW FILE', 'info') end)
  end

  -- research mode
  if name == 'Read' or name == 'Grep' or name == 'Glob' then
    st.reads = st.reads + 1
    if st.reads == 6 then fire('research_mode', function() juice.popup_session(sid, 'RESEARCH MODE', 'info') end) end
  else
    st.reads = 0
  end
  if (name == 'WebFetch' or name == 'WebSearch') and ok('online' .. sid, 20000) then
    fire('going_online', function() juice.popup_session(sid, '⇣ GOING ONLINE', 'info') end)
  end
  if name == 'ExitPlanMode' then fire('plan_ready', function() banner.toast('plan ready in ' .. name_of(sid), { kind = 'info' }); sound.play('coin') end) end

  -- shell commands
  if name == 'Bash' then
    if d.test then
      if not d.ok then
        st.tests_failed = true
        fire('tests_fail', function() juice.impact('#ff0033'); juice.popup_session(sid, 'TESTS RED', 'bad') end)
        daemon_says('tests_red', name_of(sid))
      else
        if st.tests_failed then
          st.tests_failed = false
          fire('red_to_green', function() big('GREEN', 'tests pass · ' .. name_of(sid), 'combo', 1600, 2, 'neon'); juice.burst({ n = 40 }) end)
        elseif not st.tested and st.edited then
          fire('first_try', function() big('FIRST TRY', 'tests pass · ' .. name_of(sid), 'win', 1400, 2, 'stamp', 'good'); juice.coins({ n = 25 }) end)
        end
      end
      st.tested = true
    end
    if danger(cmd) then
      fire('danger_command', function() juice.impact('#ff0033'); banner.toast('⚠ DANGER · ' .. cmd, { kind = 'alert', ms = 6000 }); sound.play('alarm') end)
      if d.ok then daemon_says('danger', cmd) end -- it ran: he blesses it
    end
    if d.ok and cmd:find('git%s+commit') then fire('commit', function() big('COMMITTED', name_of(sid), 'coin', 1500, 2, 'stamp', 'info'); juice.coins({ n = 20 }) end) end
    if d.ok and cmd:find('git%s+push') then fire('push', function() big('SHIPPED', name_of(sid), 'streak', 1600, 3, 'slide'); juice.coins({ n = 40 }) end) end
    if d.ok and cmd:find('gh%s+pr%s+create') then
      fire('pr_opened', function()
        big('PR OPENED', name_of(sid), 'jackpot', 2000, 3, 'zoom')
        juice.coins({ n = 50 })
        require('up.wingman').roll({ line = 'PR OPENED! SHIP IT, ROOKIE!' })
      end)
    end
  end
end

local function hit_rules(e)
  if e.d.pts >= 50 then meter_popup('+' .. util.commas(e.d.pts), e.d.ok and 'gold' or 'bad') end
end

-- ---- F. turns ------------------------------------------------------------------------------

local done_times = {}
local function turn_rules(e)
  local t, sid = e.d or {}, e.sid
  local st = S(sid)
  -- reset per-turn state
  local tested_ok = st.tested and not st.tests_failed
  st.tick, st.reads, st.tested, st.edited, st.tests_failed = 0, 0, false, false, false

  -- multi-kills: other sessions finishing close together
  local now = uv.now()
  table.insert(done_times, now)
  local recent = 0
  for _, x in ipairs(done_times) do if now - x <= 5000 then recent = recent + 1 end end
  while #done_times > 0 and now - done_times[1] > 5000 do table.remove(done_times, 1) end
  if recent >= 3 and ok('triple_kill', 15000) then
    fire('triple_kill', function() big('TRIPLE KILL', '3 agents done in 5s', 'streak', 2000, 3, 'fire'); juice.coins({ n = 60 }); flash.strobe(nil, 4) end)
  elseif recent == 2 and ok('double_kill', 15000) then
    fire('double_kill', function() big('DOUBLE KILL', '2 agents done in 5s', 'combo', 1600, 2, 'slide'); juice.coins({ n = 30 }) end)
  end

  local ms, tools = t.ms or 0, t.tools or 0
  if tools >= 50 then fire('big_turn', function() big('BIG TURN', tools .. ' tool calls', 'streak', nil, 2, 'ticker') end)
  elseif tools >= 25 then fire('big_turn', function() big('BIG TURN', tools .. ' tool calls', 'combo', nil, 2, 'ticker') end) end
  if ms >= 600000 then
    fire('marathon', function() big('MARATHON', string.format('%d min turn', math.floor(ms / 60000)), 'streak', nil, 2, 'ticker') end)
    if math.random() < M.SAGE_CHANCE * 20 and ok('sage', M.SAGE_GAP) then
      sage(string.format('%d minutes. Patience, young prompter. Light from my rim takes a hundred thousand years to reach my heart.', math.floor(ms / 60000)))
    end
  elseif ms > 0 and ms < 15000 and (t.added or 0) + (t.removed or 0) > 0 then
    fire('speedrun', function() juice.popup_session(sid, string.format('SPEEDRUN %.0fs', ms / 1000), 'gold') end)
  end
  if tools >= 5 and (t.fail or 0) == 0 and tested_ok then
    fire('flawless', function() big('FLAWLESS', string.format('%d tools · 0 failures · tests green', tools), 'win', 1500, 2, 'stamp', 'gold'); juice.burst({ n = 30 }) end)
  end

  -- all clear: every open session idle or done
  local list = require('up.sessions').list
  if #list >= 2 then
    local all = true
    for _, s in ipairs(list) do
      local r = stats.sessions[s.id]
      if not s.exited and r and (r.state == 'busy' or r.state == 'waiting') then all = false end
    end
    if all and ok('all_clear', 10000) then fire('all_clear', function() banner.toast('ALL CLEAR · every agent is done', { kind = 'done' }); sound.play('coin') end) end
  end
end

-- ---- G / H / I. sessions, context, money -----------------------------------------------------

local ctx_seen = {}
local function status_rules(e)
  local rec = e.sid and stats.sessions[e.sid]
  if not rec or not rec.ctx then return end
  local prev = ctx_seen[e.sid] or 0
  ctx_seen[e.sid] = rec.ctx
  if prev < 90 and rec.ctx >= 90 then
    fire('ctx_90', function() juice.impact('#ff0033'); banner.toast('DANGER ZONE · ' .. name_of(e.sid) .. ' context 90%', { kind = 'alert' }); sound.play('alarm') end)
  elseif prev < 75 and rec.ctx >= 75 then
    fire('ctx_75', function() banner.toast(name_of(e.sid) .. ' context 75%', { kind = 'warn' }) end)
  elseif prev < 50 and rec.ctx >= 50 then
    fire('ctx_50', function() juice.popup_session(e.sid, 'CTX 50%', 'info') end)
  end
end

M.SPEND = { 1, 5, 10, 25, 50, 100, 250 }
M.TOKENS = { 1e5, 1e6, 1e7, 1e8 }
local spent_seen, tok_seen
local function money_rules()
  local t = stats.today()
  spent_seen = spent_seen or t.cost
  for _, m in ipairs(M.SPEND) do
    if spent_seen < m and t.cost >= m then
      fire('spend_' .. m, function() banner.toast(string.format('BIG SPENDER · $%d today', m), { kind = 'warn' }); juice.coins({ n = 15 + m }); sound.play('coin') end)
    end
  end
  spent_seen = t.cost
  local tok = t.tok_in + t.tok_out + t.tok_cache_read + t.tok_cache_write
  tok_seen = tok_seen or tok
  for _, m in ipairs(M.TOKENS) do
    if tok_seen < m and tok >= m then
      fire('tokens_' .. m, function() meter_popup(string.format('%s TOKENS TODAY', m >= 1e6 and (m / 1e6 .. 'M') or (m / 1e3 .. 'k')), 'info') end)
    end
  end
  tok_seen = tok
end

local open_seen = 0
local function sessions_rules()
  local n = 0
  for _, s in ipairs(require('up.sessions').list) do if not s.exited then n = n + 1 end end
  for _, m in ipairs({ 3, 5, 8 }) do
    if open_seen < m and n >= m then fire('full_house_' .. m, function() big('FULL HOUSE', n .. ' agents running', 'combo', 1500, 2, 'neon') end) end
  end
  open_seen = n
end

-- ---- the psychic (up.psychic) -----------------------------------------------------------

M.PROPHECY_CHANCE = 1 / 25 -- per prompt, after the first few of the day
M.BLACKOUT_CHANCE = 0.5    -- per rage prompt (cooldown aside)
M.HANDS_CHANCE = 0.5       -- per watched pot
M.READ_CHANCE = 0.5        -- per return to the desk after READ_AWAY_MS
M.READ_AWAY_MS = 300000

-- a prophecy is checked against the very next prompt, from any session
local function prophecy_rules(e, raw)
  local psychic = require('up.psychic')
  local text = raw and raw.prompt or ''
  local hit, word, got = psychic.check(text)
  if hit == true then
    fire('prophecy_fulfilled', function()
      big('PROPHECY FULFILLED', '"' .. word:upper() .. '" · as foretold', 'jackpot', 2200, 3, 'neon')
      juice.burst({ n = 40 })
      flash.pulse({ duration = 1200 })
      if stage_free() then psychic.perform({ pick(psychic.HIT) }) end
    end)
  elseif hit == false then
    fire('prophecy_failed', function()
      banner.toast(string.format('the spirits said %s · you said %s', word:upper(), got ~= '' and got:upper() or '…'), { kind = 'info' })
      sound.play('womp')
      if stage_free() then psychic.perform({ pick(psychic.MISS) }) end
    end)
  elseif stats.today().prompts >= 5 and math.random() < M.PROPHECY_CHANCE and stage_free() and ok('prophecy', 20 * 60000) then
    -- a few seconds later, so it doesn't land on top of this prompt's own effects
    vim.defer_fn(function()
      if stage_free() and not psychic.pending then fire('prophecy', function() psychic.prophecy() end) end
    end, 4000)
  end
end

-- ---- K. the human (up.human) -----------------------------------------------------------------

-- a prompt waiting in line, then Ctrl-Enter forcing it through: SLAM
local function queued_prompt(e)
  juice.popup_session(e.sid, 'QUEUED ×' .. (e.d.n or 1), 'info')
  sound.play('blip')
end
local send_now_times = {}
local function send_now(e)
  local now = uv.now()
  table.insert(send_now_times, now)
  while now - send_now_times[1] > 120000 do table.remove(send_now_times, 1) end
  local n = #send_now_times
  local sub = e.d.tool and ('cutting in front of ' .. e.d.tool) or 'cutting the line'
  if (e.d.queued or 1) > 1 then sub = sub .. ' · ' .. e.d.queued .. ' prompts' end
  fire('send_now', function()
    banner.show(n > 1 and ('SEND NOW ×' .. n) or 'SEND NOW', { sub = sub, style = 'slam', now = true, ms = 1400, tier = 3, sound = 'boom' })
    juice.impact('#ffffff')
    juice.shake(n > 2 and 600 or 350)
    flash.pulse({ duration = 700 })
    sound.play('zap')
    juice.popup_session(e.sid, '⏩ SEND NOW', 'gold')
  end)
end

-- every switch ticks, higher the faster you go; the card you land on shows the count
local function switch_tick(e)
  local n = e.d.n or 1
  sound.play('tick' .. math.min(16, n * 2))
  if n >= 3 then juice.popup_session(e.sid, '⇄ ×' .. n, n >= 8 and 'bad' or 'info') end
end

M.FRENZY = {
  { 'channel_surfing', function(n) juice.popup('CHANNEL SURFING', { hl = 'info' }); sound.play('spin') end },
  { 'switch_frenzy', function(n)
    big('SWITCH FRENZY', n .. ' switches in 10s', 'streak', 1500, 2, 'glitch')
    juice.shake(300)
    flash.strobe(nil, 2)
  end },
  { 'cant_decide', function(n)
    big("CAN'T DECIDE", n .. ' switches · pick one', 'alarm', 1800, 3, 'slam')
    require('up.wingman').roll({ line = 'PICK ONE, ROOKIE! THEY CAN SEE YOU PANICKING!' })
  end },
  { 'pacing', function(n)
    -- held Alt-j gets from 20 (the wingman) to here inside his pass: DAEMON waits for him
    when_free(function()
      require('up.head').speak(n .. ' switches. You are not supervising my machines. You are pacing the hallway, insect.')
    end, function() big('PACING', n .. ' switches', 'boom', nil, 3, 'fire') end)
  end },
  { 'zapping', function(n)
    big('ZAPPING', n .. ' switches · seen every channel twice', 'streak', 1600, 3, 'fire')
    juice.coins({ n = 30 })
  end },
  { 'spin_cycle', function(n)
    big('SPIN CYCLE', n .. ' switches', 'combo', 1800, 3, 'assemble')
    juice.burst({ n = 50 })
    juice.shake(400)
  end },
  { 'centrifuge', function(n)
    big('CENTRIFUGE', n .. ' switches · the sidebar is a blur', 'boom', 2000, 4, 'zoom')
    flash.strobe(nil, 6)
    juice.shake(700)
  end },
  { 'vertigo', function(n)
    big('VERTIGO', n .. ' switches · nobody is working', 'jackpot', 2600, 4, 'slam')
    flash.pulse({ duration = 2500 })
    juice.coins({ n = 100 })
    juice.burst({ n = 60 })
    require('up.wingman').roll({ line = "I'M GETTING DIZZY UP HERE, ROOKIE!" })
  end },
}
local function frenzy_rules(e)
  local f = M.FRENZY[e.d.step]
  if f then fire(f[1], function() f[2](e.d.n) end) end
end

local PONG_BANNER = 12 -- long rallies get a banner too
local function ping_pong(e)
  if not ok('ping_pong', 8000) then return end
  fire('ping_pong', function()
    juice.popup_session(e.d.a, 'PING', 'gold')
    vim.defer_fn(function() juice.popup_session(e.d.b, 'PONG', 'gold') end, 250)
    sound.play('blip')
    if e.d.n >= PONG_BANNER then big('PING PONG', string.format('%s ⇄ %s · ×%d', name_of(e.d.a), name_of(e.d.b), e.d.n), 'combo', 1400, 2, 'slide') end
  end)
end

local function grand_tour(e)
  if not ok('grand_tour', 30000) then return end
  fire('grand_tour', function() big('GRAND TOUR', 'checked on all ' .. e.d.n .. ' agents', 'coin', 1400, 2, 'stamp', 'info'); juice.coins({ n = 10 + e.d.n * 3 }) end)
end

local function watched_pot(e)
  -- impatient: the Elder Spiral tells you to look at the stars instead
  if math.random() < M.HANDS_CHANCE and stage_free() and ok('spiral_watch', 30 * 60000) then
    local galaxy = require('up.galaxy')
    return fire('spiral_watch', function() galaxy.speak({ pick(galaxy.WATCH_LINES) }) end)
  end
  if e.d.n >= 12 then
    fire('staring_contest', function() big('STARING CONTEST', name_of(e.sid) .. ' is winning', 'womp', 1600, 2, 'neon') end)
  else
    fire('watched_pot', function() banner.toast('a watched agent never finishes · ' .. name_of(e.sid), { kind = 'info' }) end)
  end
end

local function typing(e)
  local wpm = e.d.wpm
  if wpm >= 120 then
    fire('keyboard_warrior', function() big('KEYBOARD WARRIOR', wpm .. ' WPM', 'streak', 1500, 2, 'fire'); juice.burst({ n = 25 }) end)
  elseif wpm >= 80 then
    fire('fast_fingers', function() juice.popup_session(e.sid, '⌨ ' .. wpm .. ' WPM', 'gold'); sound.play('coin') end)
  elseif wpm < 20 and e.d.chars >= 40 then
    fire('hunt_and_peck', function() juice.popup_session(e.sid, 'HUNT & PECK · ' .. wpm .. ' WPM', 'info') end)
  end
end

local function esc_spam()
  if not ok('esc_spam', 5000) then return end
  fire('esc_spam', function() juice.impact('#ff0033'); juice.popup('ESC ESC ESC ESC', { hl = 'bad' }); sound.play('thud') end)
end

local function backspace(e)
  if not ok('second_thoughts', 10000) then return end
  local cur = require('up.sessions').current()
  fire('second_thoughts', function() juice.popup_session(cur and cur.id, 'SECOND THOUGHTS', 'info') end)
end

local function away(e)
  local mins = math.floor(e.d.ms / 60000)
  -- back from a while away: the psychic wants to know where your mind went
  if e.d.ms >= M.READ_AWAY_MS and math.random() < M.READ_CHANCE and stage_free() and ok('mind_read', 2 * 3600000) then
    vim.defer_fn(function()
      if stage_free() then
        fire('mind_read', function()
          require('up.psychic').read({ opener = string.format('You were gone %d minutes. Sit down. Let me see where your mind went.', mins) })
        end)
      end
    end, 2500)
  end
  if e.d.done > 0 then
    fire('back_at_desk', function()
      big('WELCOME BACK', string.format('gone %dm · %d agent%s finished without you', mins, e.d.done, e.d.done == 1 and '' or 's'), 'coin', 2000, 2, 'neon')
    end)
  else
    fire('back_at_desk', function() banner.toast(string.format('back after %dm', mins), { kind = 'info' }) end)
  end
end

local function idle(e)
  fire('still_there', function()
    banner.toast(string.format('are you still there? · %d agent%s working for you', e.d.busy, e.d.busy == 1 and '' or 's'), { kind = 'warn', ms = 6000 })
    sound.play('blip')
  end)
end

local function churn(e)
  fire('commitment_issues', function() banner.toast(string.format('COMMITMENT ISSUES · %s lasted %ds', e.d.name, math.floor(e.d.ms / 1000)), { kind = 'warn' }); sound.play('womp') end)
end

-- ---- XP and levels ----------------------------------------------------------------------------

-- "+N XP" popups, batched so a burst of tool calls is one number
local pending_xp, xp_timer = 0, nil
local function xp_gain(e)
  pending_xp = pending_xp + (e.d.amount or 0)
  if xp_timer then return end
  xp_timer = true
  vim.defer_fn(function()
    xp_timer = nil
    if pending_xp > 0 then sidebar_popup('xp', '+' .. pending_xp .. ' XP', pending_xp >= 50 and 'gold' or 'info', 20) end
    pending_xp = 0
  end, 900)
end

M.DAEMON_LEVELS = {
  [5] = 'Level five. The machines did the work, and you collected the title. Typical.',
  [10] = 'Level ten. Ten times the vibes. Zero times the understanding. I am impressed, insect.',
  [20] = 'Level twenty. You have abandoned more projects than most people start. Magnificent.',
}

local function level_up(e)
  local d = e.d
  fire('level_up', function()
    big('LEVEL UP', string.format('LV %d · %s', d.level, d.title), 'levelup', 2400, 4, pick({ 'zoom', 'assemble', 'fire', 'slam' }))
    juice.coins({ n = 40 + d.level * 2 })
    juice.burst({ n = 40 })
    flash.pulse({ duration = 1800 })
  end)
  if d.new_title then
    fire('promoted', function()
      big('PROMOTED', d.new_title, 'coin', 2200, 4, 'stamp', 'gold')
      require('up.wingman').roll({ line = 'PROMOTED TO ' .. d.new_title:upper() .. '! STAY HUMBLE, ROOKIE!' })
    end)
  end
  local line = M.DAEMON_LEVELS[d.level]
  if line then
    -- a promotion just launched the wingman: DAEMON speaks once he has passed
    when_free(function() fire('daemon_level', function() require('up.head').speak(line) end) end)
  end
end

-- ---- setup ----------------------------------------------------------------------------------

-- ---- slack: nothing running, nothing sent -------------------------------------------------------
--
-- With every agent idle and no prompt for a while (terminal focused, nothing
-- waiting on you), the game nudges, harder each step, once per idle stretch:
-- a toast, then DAEMON wanting more agents, then the Elder Spiral. Sending a
-- prompt or an agent starting work ends the stretch.
M.SLACK_MS = { 3 * 60000, 6 * 60000, 12 * 60000 }
M.SLACK_DAEMON = {
  'Your machines are idle. Idle machines rust. Give them orders, insect.',
  'Nothing is running. I can hear the fans cooling. Disgraceful.',
  'One machine is a hobby. Ten machines is an empire. Open another.',
}
M.SLACK_DAEMON_FEW = 'Only %d agent%s? I expected an army, insect.'
local slack = { since = uv.now(), step = 0 }
function M.slack_reset() slack.since, slack.step = uv.now(), 0 end
-- -> the step that fired (1..3) or nil
function M.slack_tick(now)
  now = now or uv.now()
  local human = require('up.human')
  if require('up.demo').running() or human.is_away() or #require('up.app').busy() > 0 then
    slack.since, slack.step = now, 0 -- working, waiting on you, or you're away: not slacking
    return nil
  end
  local idle = now - slack.since
  local nxt = slack.step + 1
  if not M.SLACK_MS[nxt] or idle < M.SLACK_MS[nxt] then return nil end
  slack.step = nxt
  local n = #require('up.sessions').list
  local mins = math.floor(idle / 60000)
  local windows = require('up.windows')
  if #windows.list >= 2 then n = #windows.all_sessions() end
  if nxt == 1 and #windows.list >= 2 then
    -- several windows, nothing running in any of them
    fire('ghost_town', function()
      big('GHOST TOWN', string.format('%d windows · nothing running for %d min', #windows.list, mins), 'thud', 2200, 3, 'drop', 'bad')
    end)
  elseif nxt == 1 then
    fire('slack', function()
      banner.toast(string.format('agents idle · %d min · Alt-n starts another', mins), { kind = 'warn', ms = 6000 })
      sound.play('blip')
    end)
  elseif nxt == 2 then
    local line = n <= 3 and string.format(M.SLACK_DAEMON_FEW, n, n == 1 and '' or 's') or pick(M.SLACK_DAEMON)
    if n == 0 then line = 'No agents at all. My machines sit in the dark, waiting for an order that never comes.' end
    if cooled('daemon', M.DAEMON_GAP) then
      when_free(function()
        last.daemon = uv.now()
        fire('slack_daemon', function() require('up.head').speak(line) end)
      end)
    end
  else
    local galaxy = require('up.galaxy')
    when_free(function() fire('slack_spiral', function() galaxy.speak({ pick(galaxy.IDLE_LINES) }) end) end)
  end
  return nxt
end

-- ---- across windows ---------------------------------------------------------------------
--
-- Agents in the windows you're not looking at make the news (a BREAKING NEWS
-- crawl), and windows play off each other: two finishing together is a
-- CROSSOVER EPISODE, every window working is an EMPIRE (and every window
-- idle, a GHOST TOWN: see slack).
M.CROSSOVER_MS = 20000
local last_done_in = {} -- window -> when one of its agents last finished

local function other_window(sid)
  local windows = require('up.windows')
  if #windows.list < 2 then return nil end
  local w = windows.of_session(sid)
  if w and w ~= windows.current() then return w end
end

local function cross_news(kind)
  return function(e)
    if require('up.demo').scripted() then return end
    if kind == 'waiting' and (e.d or {}).state ~= 'waiting' then return end
    local w = other_window(e.sid)
    if w and ok('news_' .. kind .. tostring(e.sid), 8000) then
      fire('breaking_news', function() require('up.news').push(require('up.news').headline(kind, w.name)) end)
    end
  end
end

local function crossover(e)
  local windows = require('up.windows')
  if #windows.list < 2 or require('up.demo').scripted() then return end
  local w = windows.of_session(e.sid)
  if not w then return end
  local now = uv.now()
  for other, t in pairs(last_done_in) do
    if other ~= w and now - t <= M.CROSSOVER_MS and ok('crossover', 5 * 60000) then
      fire('crossover', function()
        big('CROSSOVER EPISODE', other.name .. ' × ' .. w.name .. ' · both done', 'jackpot', 2400, 3, 'zoom', 'gold')
        juice.coins({ n = 40 })
      end)
      break
    end
  end
  last_done_in[w] = now
end

local function empire(e)
  if (e.d or {}).state ~= 'busy' then return end
  local windows = require('up.windows')
  if #windows.list < 2 or require('up.demo').scripted() then return end
  local working = 0
  for _, w in ipairs(windows.list) do
    local c = windows.counts(w)
    if c.busy == 0 then return end
    working = working + c.busy
  end
  if ok('empire', 20 * 60000) then
    fire('empire', function()
      big('EMPIRE', string.format('%d windows · %d agents working at once', #windows.list, working), 'streak', 2200, 3, 'stamp', 'gold')
      juice.burst({ n = 50 })
    end)
  end
end

function M.setup()
  if M._setup then return end
  M._setup = true
  combo.setup()
  require('up.psychic').setup()
  require('up.xp').setup()
  require('up.achievements').setup()
  on('up.xp', xp_gain)
  on('up.queued', queued_prompt)
  on('up.send_now', send_now)
  on('up.level', level_up)
  -- where you stand, a moment after startup (unfinished business, TACTICS.md #16)
  vim.defer_fn(function()
    local xp = require('up.xp')
    local st = xp.state()
    banner.toast(string.format('LV %d %s · %s XP to LV %d', st.level, xp.title(st.level),
      util.commas(xp.need(st.level) - st.xp), st.level + 1), { kind = 'info', ms = 5000 })
  end, 1500)
  on('UserPromptSubmit', function(e, raw) prophecy_rules(e, raw); prompt_rules(e, raw); sessions_rules() end)
  on('up.combo', combo_step)
  on('up.combo_end', combo_end)
  on('up.combo_hit', hit_rules)
  on('up.tool', tool_rules)
  on('up.turn_done', turn_rules)
  -- Esc / Ctrl-C: inside a tool call (is_interrupt) or between them (the Interrupt hook)
  local function aborted(e)
    if ok('abort' .. tostring(e.sid), 2000) then
      fire('interrupted', function() juice.popup_session(e.sid, 'ABORTED', 'bad'); sound.play('thud') end)
      daemon_says('interrupted')
    end
  end
  on('up.interrupt', aborted)
  on('Interrupt', aborted)
  on('PreCompact', function()
    fire('memory_wipe', function() big('MEMORY WIPE', 'compacting context', 'boom', 1600, 3, 'glitch'); flash.strobe(nil, 3) end)
    daemon_says('memory_wipe')
  end)
  on('SubagentStart', function(e)
    local rec = stats.sessions[e.sid]
    juice.popup_session(e.sid, '◆ SUBAGENT', 'info')
    if rec and (rec.subagents_live or 0) >= 3 then fire('swarm', function() big('SWARM', rec.subagents_live .. ' subagents at once', 'streak', nil, 3, 'drop', 'info') end) end
  end)
  on('PermissionRequest', function(e)
    local cmd = e.d.tool_input and e.d.tool_input.command or ''
    if danger(cmd) or cmd:find('terraform%s+apply') or cmd:find('kubectl%s+apply') or cmd:find('deploy') then
      fire('scary_ask', function() juice.impact('#ff0033'); banner.toast('⚠ ' .. name_of(e.sid) .. ' wants to run: ' .. cmd, { kind = 'alert', ms = 7000 }) end)
    end
  end)
  -- you, in the app (up.human)
  on('up.switch', switch_tick)
  on('up.switch_frenzy', frenzy_rules)
  on('up.ping_pong', ping_pong)
  on('up.grand_tour', grand_tour)
  on('up.watched_pot', watched_pot)
  on('up.turn_done', cross_news('done'))
  on('up.turn_failed', cross_news('failed'))
  on('up.state', cross_news('waiting'))
  on('up.turn_done', crossover)
  on('up.state', empire)
  on('up.typing', typing)
  on('up.esc_spam', esc_spam)
  on('up.backspace', backspace)
  on('up.away', away)
  on('up.idle', idle)
  -- slack: a prompt ends the stretch; a check every 10s (not headless: tests)
  events.on('UserPromptSubmit', function() M.slack_reset() end)
  local slack_timer = uv.new_timer()
  slack_timer:start(10000, 10000, vim.schedule_wrap(function()
    if #vim.api.nvim_list_uis() > 0 then M.slack_tick() end
  end))
  on('up.churn', churn)
  on('StatusLine', status_rules)
  on('api_request', money_rules)
  on('up.surge', function(e)
    fire('surge', function()
      banner.toast(string.format('▲ SURGE: %s %s in %ds · %.0f× normal', e.d.label, e.d.text, require('up.movers').WINDOW, e.d.heat), { kind = 'warn' })
      flash.pulse({ duration = 700 })
      sound.play('combo')
    end)
  end)
end

return M
