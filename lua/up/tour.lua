-- The feature tour (`ultraprompt --tour`, :UpTour): every feature, one at a
-- time, each checked off on a list in the top right corner as it really
-- happens. A demo you can watch and a test you can read: a step passes only
-- when its effect showed up on screen or its rule fired, never because it
-- was started.
--
-- Fake agents (tools/fake_agent.lua) do the agent parts through the real
-- pipeline (hooks, OTLP, status line), so cards, alerts and game rules run
-- for real. Free, no tokens. It runs on the demo's stage and sandbox (up.demo):
-- your level, achievements, combo records and psychic stay untouched.
--
-- Steps are in M.plan(): add a feature there. A step is
--   step(title, function(finish) ... finish(true | false | 'skip', why) end, opts)
-- opts: { timeout (ms), watch = fn -> true once the effect is on screen }

local events = require('up.events')
local stats = require('up.stats')
local sessions = require('up.sessions')
local banner = require('up.banner')
local anim = require('up.anim')
local util = require('up.util')
local api = vim.api
local uv = vim.uv
local M = {}

local tour = nil -- the running tour
local last = nil -- the last tour, finished or not (its list stays up)

util.highlights(function(set)
  set('UpTourBg', { fg = '#c8d3e0', bg = '#0b0f14' })
  set('UpTourBorder', { fg = '#22d3d0', bg = '#0b0f14' })
  set('UpTourHead', { fg = '#000000', bg = '#22d3d0', bold = true })
  set('UpTourPass', { fg = '#3dff8f', bg = '#0b0f14' })
  set('UpTourFail', { fg = '#ff3b5c', bg = '#0b0f14', bold = true })
  set('UpTourWhy', { fg = '#ff8a9c', bg = '#0b0f14', italic = true })
  set('UpTourRun', { fg = '#ffd000', bg = '#0b0f14', bold = true })
  set('UpTourTodo', { fg = '#4b5563', bg = '#0b0f14' })
  set('UpTourSkip', { fg = '#8a94a3', bg = '#0b0f14' })
end)

M.ICON = { todo = '·', run = '▶', pass = '✓', fail = '✗', skip = '–' }
M.WIDTH = 44

-- ---- the list ----------------------------------------------------------------------

local ns = api.nvim_create_namespace('up_tour')

local function counts(t)
  local c = { pass = 0, fail = 0, skip = 0, todo = 0, run = 0 }
  for _, s in ipairs(t.steps) do c[s.state] = c[s.state] + 1 end
  return c
end

local function draw(t)
  t = t or last
  if not t then return end
  local w = M.WIDTH
  local c = counts(t)
  local head = string.format(' FEATURE TOUR  %d/%d', c.pass + c.fail + c.skip, #t.steps)
  local lines = { head .. string.rep(' ', w - vim.fn.strdisplaywidth(head)),
    string.format(' ✓ %d passed   ✗ %d failed   – %d skipped', c.pass, c.fail, c.skip), '' }
  local marks = { { 0, 'UpTourHead' } }
  local rows = {}
  for i, s in ipairs(t.steps) do
    local title = string.format(' %s %2d  %s', M.ICON[s.state], i, s.title)
    if vim.fn.strdisplaywidth(title) > w - 1 then title = vim.fn.strcharpart(title, 0, w - 2) .. '…' end
    rows[#rows + 1] = { title, s.state == 'pass' and 'UpTourPass' or s.state == 'fail' and 'UpTourFail'
      or s.state == 'run' and 'UpTourRun' or s.state == 'skip' and 'UpTourSkip' or 'UpTourTodo', i }
    if s.why and s.state ~= 'pass' then
      for _, l in ipairs(util.wrap(s.why, w - 8)) do rows[#rows + 1] = { '       ' .. l, s.state == 'fail' and 'UpTourWhy' or 'UpTourSkip', i } end
    end
  end
  -- room for as many rows as fit; keep the current step in view
  local room = math.max(5, vim.o.lines - vim.o.cmdheight - 6 - #lines)
  local cur = 1
  for k, r in ipairs(rows) do if r[3] == (t.i or 1) then cur = k break end end
  local first = math.max(1, math.min(cur - math.floor(room / 3), #rows - room + 1))
  for k = first, math.min(#rows, first + room - 1) do
    lines[#lines + 1] = rows[k][1]
    marks[#marks + 1] = { #lines - 1, rows[k][2] }
  end
  local h = #lines
  if not (t.win and api.nvim_win_is_valid(t.win)) then
    t.buf = api.nvim_create_buf(false, true)
    vim.bo[t.buf].bufhidden = 'wipe'
    -- app-wide like every effect: it follows you to another window
    t.win = anim.float(t.buf, false, { relative = 'editor', row = 0, col = math.max(0, vim.o.columns - w - 2),
      width = w, height = h, border = 'rounded', zindex = 45, focusable = false, noautocmd = true })
    anim.winhl(t.win, 'NormalFloat:UpTourBg,FloatBorder:UpTourBorder')
  else
    anim.place(t.win, { relative = 'editor', row = 0, col = math.max(0, vim.o.columns - w - 2), height = h })
  end
  api.nvim_buf_set_lines(t.buf, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(t.buf, ns, 0, -1)
  for _, m in ipairs(marks) do
    api.nvim_buf_set_extmark(t.buf, ns, m[1], 0, { end_row = m[1], end_col = #lines[m[1] + 1], hl_group = m[2] })
  end
end

-- ---- helpers ------------------------------------------------------------------------

-- poll pred every 100ms; cb() once it holds, or on_timeout() after max ms
local function wait_until(t, pred, cb, max, on_timeout)
  local t0 = uv.now()
  anim.every(100, function()
    if tour ~= t then return false end
    local ok, v = pcall(pred)
    if ok and v then cb(); return false end
    if uv.now() - t0 >= max then
      if on_timeout then on_timeout() end
      return false
    end
  end)
end

local function rec(s) return stats.sessions[s.id] end
local function turns(s) return rec(s) and rec(s).b.turns or 0 end
local function state(s) return rec(s) and rec(s).state end

-- the rules in `names` fired since `base` (a copy of up.game's counts):
-- -> true, or false and what is missing
local function fired(base, names)
  local game = require('up.game')
  local missing = {}
  for _, n in ipairs(names) do
    local hit = false
    if n:sub(-1) == '*' then -- a family: spend_*, tokens_*
      for k, v in pairs(game.fired) do
        if k:find('^' .. vim.pesc(n:sub(1, -2))) and v > (base[k] or 0) then hit = true end
      end
    else
      hit = (game.fired[n] or 0) > (base[n] or 0)
    end
    if not hit then missing[#missing + 1] = n end
  end
  if #missing == 0 then return true end
  return false, 'did not fire: ' .. table.concat(missing, ', ')
end

-- ---- the runner ---------------------------------------------------------------------

-- Add a step. run(finish, ctx): ctx.base is up.game's counts when it started.
local function step(t, title, run, opts)
  opts = opts or {}
  local item = { title = title, state = 'todo' }
  t.steps[#t.steps + 1] = item
  local timeout = opts.timeout or 30000
  require('up.demo').stage('tour: ' .. title, function(done)
    if tour ~= t then return done() end
    t.i = #vim.tbl_filter(function(s) return s.state ~= 'todo' end, t.steps) + 1
    item.state = 'run'
    draw(t)
    local ctx = { base = vim.deepcopy(require('up.game').fired), seen = not opts.watch }
    local over = false
    local function finish(ok, why)
      if over then return end
      over = true
      if ok == true and not ctx.seen then ok, why = false, why or 'never showed on screen' end
      item.state = ok == 'skip' and 'skip' or ok and 'pass' or 'fail'
      item.why = why
      if item.state == 'fail' then vim.notify(string.format('tour: ✗ %s: %s', title, why or 'failed'), vim.log.levels.WARN) end
      draw(t)
      anim.after(opts.gap or 500, done)
    end
    if opts.watch then
      anim.every(50, function()
        if over then return false end
        local ok, v = pcall(opts.watch)
        if ok and v then ctx.seen = true; return false end
      end)
    end
    anim.after(timeout, function() finish(false, 'timed out') end)
    local ok, err = pcall(run, finish, ctx)
    if not ok then finish(false, tostring(err)) end
  end, timeout + 5000)
end

-- ---- the plan ---------------------------------------------------------------------------

M.AGENTS = {
  { name = 'api-server', script = 'api,ship,quick,finale' },
  { name = 'infra', script = 'infra,chaos,finale' },
  { name = 'thinker', script = 'brain,slow,finale' },
}

function M.plan(t, opts)
  local demo, game = require('up.demo'), require('up.game')
  local flash, sound = require('up.flash'), require('up.sound')
  local speed = opts.speed or 1
  local AGENT_MS = math.floor(90000 * math.max(speed, 0.3))
  local A, B, C, W2 -- the agents: api-server, infra, thinker, and one in a second window
  local start = {} -- step contexts kept for later checks
  local function S(title, run, o) step(t, title, run, o) end
  local function type_into(s, text, cb, ms)
    if sessions.index(s) then sessions.switch(sessions.index(s)) end
    demo.type(s, text, cb, ms or 15)
  end
  -- type a prompt, then finish when its turn is over
  local function turn(s, text, finish, after)
    local n0 = turns(s)
    type_into(s, text)
    wait_until(t, function() return turns(s) > n0 end, function() (after or finish)(true) end, AGENT_MS)
  end

  -- ---- effects -------------------------------------------------------------------------
  S('Title card', function(finish)
    flash.pulse({ duration = 1800 })
    banner.show('FEATURE TOUR', { sub = 'EVERY FEATURE · CHECKED AS IT HAPPENS · $0.00', sound = 'streak', ms = 2600, now = true, style = 'assemble' })
    anim.after(2800, function() finish(true) end)
  end, { watch = function() return #banner.active() > 0 end })

  S('Banners: all ten styles', function(finish)
    banner.clear()
    local seen, k = {}, 0
    anim.every(100, function()
      if tour ~= t then return false end
      for _, h in ipairs(banner.active()) do seen[h.style] = true end
      if k < #banner.STYLES and #banner.active() < banner.MAX_ACTIVE and banner.queued() == 0 then
        k = k + 1
        local style = banner.STYLES[k]
        banner.show(style:upper(), { style = style, sub = 'banner style ' .. k .. ' of ' .. #banner.STYLES, ms = 1300 })
      end
      if k == #banner.STYLES and #banner.active() == 0 and banner.queued() == 0 then
        local missing = vim.tbl_filter(function(st) return not seen[st] end, banner.STYLES)
        finish(#missing == 0, #missing > 0 and ('not shown: ' .. table.concat(missing, ', ')) or nil)
        return false
      end
    end)
  end, { timeout = 40000 })

  S('Toasts', function(finish)
    banner.toast('a toast: small notices stack here', { kind = 'info', ms = 3500 })
    anim.after(400, function() banner.toast('warnings are amber', { kind = 'warn', ms = 3000 }) end)
    anim.after(800, function() banner.toast('✓ done is green', { kind = 'done', ms = 2600 }) end)
    anim.after(2000, function() finish(true) end)
  end, { watch = function() return #banner.toasts() >= 3 end })

  S('UI pulse, strobe and screen tint', function(finish)
    flash.pulse({ duration = 1500 })
    flash.strobe(nil, 6)
    anim.after(1700, function() flash.tint('#ff0033', 300, 60) end)
    anim.after(2300, function() finish(true) end)
  end, { watch = function() return flash.pulsing() end })

  S('Juice: popups, coins, confetti, shake', function(finish)
    local juice = require('up.juice')
    juice.popup('+100 XP', { hl = 'gold' })
    juice.coins({ n = 40 })
    anim.after(600, function() juice.burst({ n = 40 }) end)
    anim.after(1200, function() juice.shake(400) end)
    anim.after(2800, function() finish(true) end)
  end, { watch = function() return require('up.juice').active() > 0 end })

  S('Slot machine: near miss, loss, pair, triple, jackpot', function(finish)
    local slots = require('up.slots')
    local outcomes, k, landed = { 'near', 'loss', 'pair', 'triple', 'jackpot' }, 0, {}
    local function nxt()
      if tour ~= t then return end
      k = k + 1
      if k > #outcomes then
        local wrong = {}
        for i, o in ipairs(outcomes) do if landed[i] ~= o then wrong[#wrong + 1] = o end end
        return finish(#wrong == 0, #wrong > 0 and ('did not land: ' .. table.concat(wrong, ', ')) or nil)
      end
      local st
      st = slots.pull({ outcome = outcomes[k], speed = 0.6, on_done = function()
        -- the reels stopped where the outcome put them
        local on = st and true
        for i = 1, 3 do on = on and st.pos[i] == st.targets[i] end
        landed[k] = on and outcomes[k] or '?'
        anim.after(300, nxt)
      end })
      if not st then anim.after(700, function() k = k - 1; nxt() end) end -- busy: try again
    end
    wait_until(t, function() return not slots.is_open() end, nxt, 15000, nxt)
  end, { timeout = 60000, watch = function() return require('up.slots').is_open() end })

  S('Sound effects', function(finish)
    if sound.muted then return finish('skip', 'muted') end
    local names = { 'combo', 'zap', 'coin', 'jackpot' }
    local ended, bad = 0, {}
    local function over(name, ok)
      ended = ended + 1
      if not ok then bad[#bad + 1] = name end
      if ended == #names then finish(#bad == 0, #bad > 0 and ('did not play: ' .. table.concat(bad, ', ')) or nil) end
    end
    for i, name in ipairs(names) do
      anim.after((i - 1) * 450, function()
        -- passes when the player says each one played to the end
        if not sound.play(name, { on_exit = function(code) over(name, code == 0) end }) then over(name, false) end
      end)
    end
  end, { timeout = 10000 })

  -- ---- characters -----------------------------------------------------------------------
  S('DAEMON speaks', function(finish)
    require('up.head').speak('This is a tour, insect. Every trick I know, one at a time. Try to keep up.',
      { on_done = function() anim.after(600, function() finish(true) end) end })
  end, { watch = function() return require('up.head').is_open() end })

  S('The wingman barrel-rolls', function(finish)
    require('up.wingman').roll({ line = 'TOUR GUIDE ON YOUR SIX, ROOKIE!', on_done = function() finish(true) end })
  end, { watch = function() return require('up.wingman').flying > 0 end })

  S('The Elder Spiral', function(finish)
    require('up.galaxy').speak(nil, { on_done = function() anim.after(500, function() finish(true) end) end })
  end, { timeout = 60000, watch = function() return require('up.galaxy').is_open() end })

  S('The psychic reads your mind', function(finish)
    require('up.psychic').read({ n = 2, on_done = function() anim.after(500, function() finish(true) end) end })
  end, { timeout = 60000, watch = function() return require('up.psychic').is_open() end })

  S("The donut (a1k0n's donut.c)", function(finish)
    local d = require('up.programs').donut({ row = 2, col = math.max(0, vim.o.columns - 84 - M.WIDTH) })
    start.donut = d
    anim.after(3500, function() d.close(); finish(true) end)
  end, { watch = function() return start.donut and start.donut.win and api.nvim_win_is_valid(start.donut.win) end })

  S('3D model: a face in ASCII', function(finish)
    local model3d = require('up.model3d')
    local obj = model3d.models() .. '/face_t0.obj'
    if vim.fn.executable(model3d.bin()) == 0 then return finish(false, 'the 3D viewer is not built (scripts/deps.sh)') end
    if vim.fn.filereadable(obj) == 0 then return finish(false, 'no model at ' .. obj) end
    local w
    w = model3d.window({ obj = obj, w = 50, h = 24, row = 3, col = math.max(0, math.floor((vim.o.columns - 50) / 2)),
      border = 'rounded', title = ' 3D ', zoom = 95, ms = 80, step = 4,
      pose = function(sec) if sec > 4 then return false end return { az = sec * 90, alt = 6 } end,
      on_close = function() finish(w and w.frames > 0, (w and w.frames or 0) == 0 and 'no frame rendered' or nil) end })
    start.model = w
  end, { timeout = 15000, watch = function() return start.model and start.model.frames > 0 end })

  -- ---- agents -----------------------------------------------------------------------------
  S('Three agents start: cards in the sidebar', function(finish)
    sessions.open_sidebar()
    local list = {}
    for _, a in ipairs(M.AGENTS) do
      local env = nil
      if a.name == 'thinker' then
        -- its one big request crosses your next spend and token milestones
        local d = stats.today()
        local tok = d.tok_in + d.tok_out + d.tok_cache_read + d.tok_cache_write
        local function above(l, v) for _, m in ipairs(l) do if m > v then return m end end return l[#l] * 2 end
        t.past_spend, t.past_tokens = d.cost >= game.SPEND[#game.SPEND], tok >= game.TOKENS[#game.TOKENS]
        env = { UP_FAKE_SPEND = string.format('%.2f', above(game.SPEND, d.cost) - d.cost + 0.05),
          UP_FAKE_TOKENS = tostring(math.floor(above(game.TOKENS, tok) - tok + 5000)) }
      end
      local s = demo.fake({ name = a.name, script = a.script, default = 'quick', speed = speed, env = env })
      list[#list + 1] = s
      t.r.sessions[#t.r.sessions + 1] = s
    end
    A, B, C = list[1], list[2], list[3]
    wait_until(t, function()
      for _, s in ipairs(list) do if not rec(s) then return false end end
      return sessions.sidebar_open()
    end, function() finish(true) end, 15000, function() finish(false, 'an agent never reported in') end)
  end)

  S('A prompt: the card goes busy', function(finish, ctx)
    start.prompt = ctx
    type_into(A, 'add rate limiting to the API, with tests')
    wait_until(t, function() return state(A) == 'busy' end, function()
      sessions.switch(sessions.index(B)) -- look away, so its finish alert shows
      finish(true)
    end, 15000)
  end)

  S('Tests fail, then pass: RED TO GREEN', function(finish, ctx)
    local n0 = turns(A)
    wait_until(t, function() return turns(A) > n0 end, function()
      finish(fired(start.prompt.base, { 'tests_fail', 'red_to_green' }))
    end, AGENT_MS)
  end, { timeout = AGENT_MS + 5000 })

  S('Finished: DONE card and an alert', function(finish)
    local found = false
    for _, x in ipairs(banner.toasts()) do if x.text:find('api-server done', 1, true) then found = true end end
    finish(found and state(A) == 'done', not found and 'no "done" toast' or ('card is ' .. tostring(state(A))))
  end)

  S('Permission: NEEDS YOU, then approved', function(finish)
    type_into(B, 'bump the aws provider and apply it')
    wait_until(t, function() return state(B) == 'waiting' end, function()
      banner.toast('infra needs you: approving…', { kind = 'warn', ms = 2500 })
      anim.after(1500, function()
        demo.type(B, '1', nil, 100)
        wait_until(t, function() return state(B) ~= 'waiting' end, function()
          local n0 = turns(B)
          wait_until(t, function() return turns(B) > n0 or state(B) == 'done' end, function() finish(true) end, AGENT_MS)
        end, 10000, function() finish(false, 'still waiting after the answer') end)
      end)
    end, AGENT_MS, function() finish(false, 'never asked') end)
  end, { timeout = AGENT_MS + 15000 })

  S('A long prompt: ESSAY', function(finish, ctx)
    start.brain = ctx
    if sessions.index(C) then sessions.switch(sessions.index(C)) end
    vim.fn.chansend(C.job, require('up.demo').ESSAY .. '\r') -- pasted
    wait_until(t, function() return state(C) == 'busy' end, function() finish(fired(ctx.base, { 'essay' })) end, 15000)
  end)

  S('Subagents under the card (Alt-e)', function(finish)
    local sub = require('up.subagents')
    wait_until(t, function() return select(2, sub.counts(C.id)) > 0 end, function()
      if not sub.is_open(C.id) then sub.toggle(C.id) end
      anim.after(1500, function() finish(sub.is_open(C.id), 'did not expand') end)
    end, AGENT_MS, function() finish(false, 'no subagent started') end)
  end, { timeout = AGENT_MS + 5000 })

  S('Research, web, a plan, a swarm', function(finish)
    local n0 = turns(C)
    wait_until(t, function() return turns(C) > n0 or state(C) == 'done' end, function()
      finish(fired(start.brain.base, { 'research_mode', 'going_online', 'plan_ready', 'swarm' }))
    end, AGENT_MS)
  end, { timeout = AGENT_MS + 5000 })
  S('Context 50 / 75 / 90 %, MEMORY WIPE', function(finish)
    finish(fired(start.brain.base, { 'ctx_50', 'ctx_75', 'ctx_90', 'memory_wipe' }))
  end, { gap = 250 })
  -- any work adds tokens, so the milestone can come before the thinker's big
  -- request: count from the start of the tour (its request makes sure one comes,
  -- unless today is already past the last one)
  S('Spend and token milestones', function(finish)
    local want = {}
    if not t.past_spend then want[#want + 1] = 'spend_*' end
    if not t.past_tokens then want[#want + 1] = 'tokens_*' end
    if #want == 0 then return finish('skip', 'today is already past every milestone') end
    finish(fired(t.base, want))
  end, { gap = 250 })

  S('Polite prompts: SO POLITE', function(finish, ctx)
    start.ship = ctx
    type_into(A, 'please ship the release, thank you so much')
    wait_until(t, function() return fired(ctx.base, { 'polite' }) end, function() finish(true) end, 10000)
  end)

  S('Shouting: CALM DOWN', function(finish, ctx)
    start.chaos = ctx
    anim.after(1200, function()
      type_into(B, 'WHY IS THE BUILD STILL RED')
      wait_until(t, function() return fired(ctx.base, { 'rage_prompt' }) end, function() finish(true) end, 10000)
    end)
  end)

  S('The psychic fakes a quit', function(finish)
    require('up.psychic').blackout({ on_done = function() anim.after(600, function() finish(true) end) end })
  end, { timeout = 60000, watch = function() return require('up.psychic').is_open() end })

  S('Shipping: FIRST TRY, FLAWLESS, COMMITTED, SHIPPED, PR', function(finish)
    wait_until(t, function() return state(A) ~= 'busy' end, function()
      finish(fired(start.ship.base, { 'first_try', 'flawless', 'commit', 'push', 'pr_opened', 'new_file' }))
    end, AGENT_MS)
  end, { timeout = AGENT_MS + 5000 })

  S('Wrecking: TILT, rm -rf, HUGE EDIT, DEMOLITION', function(finish)
    wait_until(t, function() return state(B) ~= 'busy' end, function()
      finish(fired(start.chaos.base, { 'tilt', 'danger_command', 'huge_edit', 'monster_diff', 'demolition', 'big_turn' }))
    end, AGENT_MS)
  end, { timeout = AGENT_MS + 5000 })

  S('Ctrl-C: ABORTED, and a LAZY PROMPT', function(finish, ctx)
    type_into(C, 'continue')
    wait_until(t, function() return state(C) == 'busy' end, function()
      anim.after(math.floor(1500 * speed) + 300, function()
        vim.fn.chansend(C.job, '\3')
        wait_until(t, function() return fired(ctx.base, { 'interrupted' }) end, function()
          finish(fired(ctx.base, { 'interrupted', 'lazy_prompt' }))
        end, 15000)
      end)
    end, 15000, function() finish(false, 'never started') end)
  end)

  S('XP: LEVEL UP', function(finish)
    local xp = require('up.xp')
    wait_until(t, function() return fired(start.prompt.base, { 'level_up' }) end, function()
      local s = xp.state()
      finish(true, nil)
      banner.toast(string.format('level %d · %s', s.level or 0, xp.title(s.level or 1)), { kind = 'info', ms = 3000 })
    end, 15000)
  end)

  S('Achievements: unlocked, then the list (Alt-a)', function(finish)
    local ach = require('up.achievements')
    local got = ach.count()
    if got == 0 then return finish(false, 'nothing unlocked') end
    local win = ach.toggle_list()
    start.ach = win
    anim.after(3500, function()
      if win and api.nvim_win_is_valid(win) then ach.toggle_list() end
      finish(true)
    end)
  end, { watch = function() return start.ach and api.nvim_win_is_valid(start.ach) end })

  S('Prophecy: the psychic sees your next prompt', function(finish, ctx)
    local psychic = require('up.psychic')
    psychic.prophecy({ word = 'ship', on_done = function()
      anim.after(500, function()
        type_into(A, 'ship it', nil, 80)
        wait_until(t, function() return fired(ctx.base, { 'prophecy_fulfilled' }) end, function()
          wait_until(t, function() return not psychic.is_open() end, function() finish(true) end, 30000)
        end, 15000, function() finish(false, 'the prophecy did not come true') end)
      end)
    end })
  end, { timeout = 75000 })

  S('Three agents done at once: TRIPLE KILL', function(finish, ctx)
    local function idle(s) return state(s) ~= 'busy' and state(s) ~= 'waiting' end
    wait_until(t, function() return idle(A) and idle(B) and idle(C) end, function()
      for _, s in ipairs({ A, B, C }) do vim.fn.chansend(s.job, 'ship it\r') end
      wait_until(t, function() return fired(ctx.base, { 'triple_kill' }) end, function() finish(true) end, AGENT_MS,
        function() finish(fired(ctx.base, { 'triple_kill' })) end)
    end, AGENT_MS, function() finish(false, 'the agents never went idle') end)
  end, { timeout = AGENT_MS * 2 })

  S('Combo: x3, x5, x8', function(finish) finish(fired(start.prompt.base, { 'combo_3', 'combo_5', 'combo_8' })) end, { gap = 250 })

  S('The hottest number flashes', function(finish)
    if t.hot then banner.toast('ran hottest: ' .. t.hot, { kind = 'info', ms = 3000 }) end
    finish(t.hot ~= nil, 'nothing ran hot')
  end)

  S('Stats dashboard (Alt-s)', function(finish)
    local dash = require('up.dashboard')
    if not dash.is_open() then dash.open() end
    anim.after(3500, function()
      local ok = dash.is_open()
      dash.close()
      finish(ok, 'closed early')
    end)
  end, { watch = function() return require('up.dashboard').is_open() end })

  S('Switching fast: SWITCH FRENZY', function(finish, ctx)
    local got = false
    local function on() got = true end
    t.r.on('up.switch_frenzy', on)
    local k = 0
    anim.every(220, function()
      if tour ~= t then return false end
      k = k + 1
      if k <= 8 then
        api.nvim_input('<A-' .. ((k - 1) % 3 + 1) .. '>')
        return
      end
      finish(got, 'no frenzy')
      return false
    end)
  end)

  -- ---- windows -----------------------------------------------------------------------------
  S('A second window, for another project', function(finish)
    local windows = require('up.windows')
    local w = windows.new(vim.fn.getcwd(), 'side-project')
    if not w then return finish(false, 'no window') end
    W2 = demo.fake({ name = 'side-agent', default = 'quick', speed = speed })
    t.r.sessions[#t.r.sessions + 1] = W2
    wait_until(t, function() return rec(W2) ~= nil end, function() finish(#windows.list >= 2) end, 15000)
  end)

  S('Effects follow you to the other window', function(finish)
    local windows = require('up.windows')
    local h = banner.show('FLIP!', { sub = 'this banner comes with you', ms = 3500, now = true, style = 'neon' })
    if not h then return finish(false, 'no banner') end
    anim.after(700, function()
      windows.prev()
      anim.after(300, function()
        local here = api.nvim_get_current_tabpage()
        local ok = h.win and api.nvim_win_is_valid(h.win) and api.nvim_win_get_tabpage(h.win) == here
        local list = t.win and api.nvim_win_is_valid(t.win) and api.nvim_win_get_tabpage(t.win) == here
        finish(ok and list, not ok and 'the banner stayed behind' or 'this list stayed behind')
      end)
    end)
  end)

  S('Every window working: EMPIRE', function(finish, ctx)
    start.windows = ctx
    t.r.live_rules = true -- the across-window rules stay out of demos; this step is about them
    game.reset_cooldown('empire', 'crossover')
    for _, s in ipairs({ W2, A }) do vim.fn.chansend(s.job, 'tidy up\r') end
    wait_until(t, function() return fired(ctx.base, { 'empire' }) end, function() finish(true) end, 15000)
  end)

  S('News from the other window: BREAKING NEWS', function(finish)
    wait_until(t, function() return fired(start.windows.base, { 'breaking_news' }) end, function() finish(true) end, AGENT_MS)
  end, { timeout = AGENT_MS + 5000, watch = function() return require('up.news').running() end })

  S('Both windows done together: CROSSOVER', function(finish)
    wait_until(t, function() return fired(start.windows.base, { 'crossover' }) end, function()
      t.r.live_rules = false
      finish(true)
    end, AGENT_MS, function() t.r.live_rules = false end)
  end, { timeout = AGENT_MS + 5000 })

  S('The window picker (Alt-w)', function(finish)
    local windows = require('up.windows')
    windows.pick()
    anim.after(1500, function()
      api.nvim_input('2')
      anim.after(800, function()
        local ok = windows.cur == 2
        anim.after(1200, function() windows.switch(1) end)
        anim.after(1500, function() finish(ok, 'did not switch') end)
      end)
    end)
  end, { watch = function()
    for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
      local b = api.nvim_win_get_buf(w)
      if api.nvim_win_get_config(w).relative ~= '' and table.concat(api.nvim_buf_get_lines(b, 0, -1, false)):find('side%-project') then return true end
    end
  end })

  S('The combo runs out: NEW HIGH SCORE', function(finish, ctx)
    local combo = require('up.combo')
    if fired(start.prompt.base, { 'high_score' }) then return finish(true) end
    local keep = combo.TIMEOUT
    combo.TIMEOUT = 2000
    t.r.cleanup[#t.r.cleanup + 1] = function() combo.TIMEOUT = keep end
    wait_until(t, function() return fired(start.prompt.base, { 'high_score' }) end, function()
      combo.TIMEOUT = keep
      finish(true)
    end, 20000)
  end)
end

-- ---- run ------------------------------------------------------------------------------------

-- opts: { speed (fake agent time multiplier), persist, on_done(results) }
function M.run(opts)
  opts = opts or {}
  local demo = require('up.demo')
  if tour then M.stop() end
  M.close_list()
  local r = demo.begin(opts)
  require('up.combo').sandbox(true)
  r.cleanup[#r.cleanup + 1] = function() require('up.combo').sandbox(false) end
  local t = { r = r, steps = {}, i = 1, t0 = uv.now(), opts = opts, base = vim.deepcopy(require('up.game').fired) }
  tour, last = t, t
  -- the hottest number, whenever something runs hot during the tour
  local movers = require('up.movers')
  anim.every(500, function()
    if tour ~= t then return false end
    if require('up.demo').running() ~= r then tour = nil; draw(t); return false end -- another demo took over
    for _, s in ipairs(r.sessions) do
      local top = movers.top(s.id)
      if top then t.hot = t.hot or (top.label .. ' ' .. top.text) end
    end
  end)
  require('up.game').reset_cooldown()
  M.plan(t, opts)
  require('up.demo').stage('tour: end', function(done) M.finish(t); done() end, 30000)
  draw(t)
  return t
end

function M.finish(t)
  if tour ~= t then return end
  local c = counts(t)
  local total = #t.steps
  local all = c.fail == 0
  t.secs = math.floor((uv.now() - t.t0) / 1000)
  banner.show(all and 'ALL CLEAR' or (c.fail .. ' FAILED'),
    { sub = string.format('%d/%d FEATURES WORK · %d SKIPPED · %ds', c.pass, total, c.skip, t.secs),
      sound = all and 'jackpot' or 'thud', ms = 3500, now = true, style = all and 'fire' or 'glitch' })
  if all then require('up.juice').coins({ n = 60 }) end
  banner.toast('tour over · the list stays up · :UpTour again, or :UpTour close', { kind = all and 'done' or 'warn', ms = 12000 })
  tour = nil
  t.r.live_rules = false
  require('up.demo').stop()
  draw(t)
  if t.opts.on_done then t.opts.on_done(M.results(t)) end
end

-- -> { { title, state, why } ... }
function M.results(t)
  t = t or last
  if not t then return nil end
  local out = {}
  for _, s in ipairs(t.steps) do out[#out + 1] = { title = s.title, state = s.state, why = s.why } end
  return out
end

function M.running() return tour end

function M.stop()
  if not tour then return end
  local t = tour
  tour = nil
  t.r.live_rules = false
  require('up.demo').stop()
  draw(t)
end

function M.close_list()
  if last and last.win then anim.close_win(last.win) end
  if last then last.win = nil end
end

-- :UpTour [close|stop]
function M.command(arg)
  if arg == 'close' then M.stop(); return M.close_list() end
  if arg == 'stop' then return M.stop() end
  M.run()
end

return M
