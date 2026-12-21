-- The demos: three fake agents (tools/fake_agent.lua) do scripted work while
-- everything we have reacts to their telemetry. No model, no tokens.
--
--   demo 1, the workday (:UpDemo, `bin/ultraprompt --demo`): sidebar cards,
--     alerts, a permission ask DAEMON makes you approve, red -> green, the
--     donut, the psychic moving your sessions with its mind, slot near miss +
--     jackpot, wingman, KILL STREAK, a prophecy fulfilled, dashboard
--   the feature tour (:UpTour, `bin/ultraprompt --tour`) is up.tour: every
--     feature once, each checked off as it happens
--   demo 2, chaos mode (:UpDemo 2, `bin/ultraprompt --demo2`): a combo
--     chained to x13 (wingman, coins, strobe), a release shipped (FIRST TRY,
--     FLAWLESS, COMMITTED, SHIPPED, PR OPENED), a build wrecked (TILT, rm -rf,
--     HUGE EDIT, MONSTER DIFF, DEMOLITION, BIG TURN), a deep thinker (research,
--     web, plan, SWARM, context 50/75/90, MEMORY WIPE, spend and token
--     milestones), lazy / rage / polite / essay prompts (the rage one makes
--     the psychic fake a quit), an interrupt, slot triple and fake win, TRIPLE
--     KILL, the psychic reading how you prompted, and a NEW HIGH SCORE
--
-- The fake agents report through the real pipeline (HTTP hooks, OTLP, status
-- line), so the only scripted part here is the direction: who types what,
-- and which character reacts. Characters take the stage one at a time.

local events = require('up.events')
local stats = require('up.stats')
local sessions = require('up.sessions')
local banner = require('up.banner')
local flash = require('up.flash')
local sound = require('up.sound')
local anim = require('up.anim')
local api = vim.api
local M = {}

M.AGENTS = {
  { name = 'api-server', script = 'api', prompt = 'add rate limiting to the API, with tests' },
  { name = 'frontend', script = 'frontend', prompt = 'make the navbar sticky and mobile friendly' },
  { name = 'infra', script = 'infra', prompt = 'bump the aws provider and apply it' },
}

-- ---- fake sessions --------------------------------------------------------------

-- A session running the fake agent. opts: { name, script, speed }
function M.fake(opts)
  opts = opts or {}
  local root = require('up').root
  return sessions.new({
    name = opts.name or 'fake',
    cmd = { vim.v.progpath, '-l', root .. '/tools/fake_agent.lua' }, -- the Neovim we run on: no Python needed
    env = vim.tbl_extend('force', {
      UP_FAKE_NAME = opts.name or 'fake', UP_FAKE_SCRIPT = opts.script or '', UP_FAKE_SPEED = tostring(opts.speed or 1),
      UP_FAKE_DEFAULT = opts.default or '',
    }, opts.env or {}),
  })
end

-- Type into a session one key at a time (like a person), then Enter.
function M.type(s, text, cb, ms)
  local i = 0
  anim.every(ms or 30, function()
    if s.exited then return false end
    i = i + 1
    if i <= #text then
      vim.fn.chansend(s.job, text:sub(i, i))
    else
      vim.fn.chansend(s.job, '\r')
      if cb then cb() end
      return false
    end
  end)
end

-- ---- the stage: one big thing at a time --------------------------------------------

local run = nil -- current demo run

local function stage(name, fn, timeout)
  local r = run
  if not r then return end
  table.insert(r.queue, { name = name, fn = fn, timeout = timeout or 20000 })
  r.pump()
end

-- for anything outside the demo that wants the stage (:UpPsychic)
function M.stage(name, fn, timeout) stage(name, fn, timeout) end

-- a psychic gag on the stage; gag(opts) is one of up.psychic's
local function psychic(name, gag, opts)
  stage(name, function(done)
    opts = opts or {}
    opts.on_done = function() anim.after(900, done) end
    gag(opts)
  end, 60000)
end

local function daemon(text)
  stage('daemon', function(done)
    require('up.head').speak(text, { on_done = function() anim.after(1900, done) end })
  end, 30000)
end

local function big(text, sub, snd, ms)
  stage('banner', function(done)
    banner.show(text, { sub = sub, sound = snd, ms = ms or 1800 })
    anim.after((ms or 1800) + 200, done)
  end)
end

local function name_of(sid)
  local s = sessions.by_id[sid]
  return s and s.name or 'agent'
end

local function total(field)
  local n = 0
  for _, s in ipairs(run and run.sessions or {}) do
    local rec = stats.sessions[s.id]
    n = n + (rec and rec.b[field] or 0)
  end
  return n
end

-- ---- reactions to telemetry ------------------------------------------------------

local function react(r)
  local mine = {}
  for _, s in ipairs(r.sessions) do mine[s.id] = s end
  local failed, done = {}, {}

  local wants = {}
  r.on('PermissionRequest', function(e)
    local ti = e.d.tool_input or {}
    wants[e.sid] = ti.command and ti.command:match('^(%S+%s*%S*)') or e.d.tool_name
  end)
  r.on('up.state', function(e)
    local s = mine[e.sid]
    if not s or e.d.state ~= 'waiting' or r.asked[e.sid] then return end
    r.asked[e.sid] = true
    daemon(string.format('Your %s agent begs for permission to run %s. Grant it, insect. Or watch it rot.',
      s.name, wants[e.sid] or 'something'))
    stage('approve', function(fin)
      sessions.switch(sessions.index(s))
      anim.after(500, function()
        M.type(s, '1', function()
          banner.toast('✓ approved ' .. s.name, { kind = 'info' })
          anim.after(900, fin)
        end, 200)
      end)
    end)
    -- then go back to watching the busiest agent
    stage('watch', function(fin)
      sessions.switch(sessions.index(r.sessions[1]))
      fin()
    end)
  end)

  r.on('up.tool', function(e)
    if not mine[e.sid] or not e.d.test then return end
    if not e.d.ok then
      failed[e.sid] = true
      flash.tint('#ff0033', 250, 60)
      sound.play('zap')
      banner.toast('✗ tests failed in ' .. name_of(e.sid) .. ', fixing…', { kind = 'warn', ms = 5000 })
    else
      failed[e.sid] = nil -- the GREEN banner comes from the game layer
    end
  end)

  r.on('up.turn_done', function(e)
    if not mine[e.sid] or done[e.sid] then return end
    done[e.sid] = true
    if vim.tbl_count(done) == #r.sessions then M.finale() end
  end)
end

-- ---- the show ---------------------------------------------------------------------

function M.finale()
  local r = run
  if not r or r.finale then return end
  r.finale = true
  local tools, added, removed = total('tools'), total('added'), total('removed')
  stage('roll', function(done)
    require('up.wingman').roll({ line = 'THREE FOR THREE, ROOKIE!', on_done = done })
  end)
  stage('streak', function(done)
    flash.pulse({ duration = 2500 })
    flash.strobe(nil, 5)
    banner.show('KILL STREAK', { sub = string.format('3 AGENTS · %d TOOLS · +%d −%d', tools, added, removed), sound = 'streak', ms = 2400, now = true, style = 'fire' })
    anim.after(2600, done)
  end)
  daemon(string.format('Three agents. %d tools. %d lines. And you did not write a single one. I am almost impressed.', tools, added + removed))
  -- the psychic foretells your next prompt, then the demo types it: PROPHECY
  -- FULFILLED comes from the game layer like any prompt
  psychic('prophecy', require('up.psychic').prophecy, { word = 'ship' })
  stage('fulfil', function(done)
    local s = r.sessions[1]
    sessions.switch(sessions.index(s))
    M.type(s, 'ship it', function()
      anim.after(2400, function()
        require('up.psychic').perform({ require('up.psychic').HIT[1] }, { on_done = function() anim.after(900, done) end })
      end)
    end, 90)
  end, 30000)
  stage('jackpot', function(done)
    require('up.slots').pull({ outcome = 'jackpot', on_done = function() done() end })
  end)
  stage('stats', function(done)
    if not require('up.dashboard').is_open() then require('up.dashboard').open() end
    anim.after(800, done)
  end)
  stage('end', function(done)
    banner.toast('demo over: type in any session (fake agents, free) · Alt-1..3 switch · Alt-s stats', { kind = 'info', ms = 12000 })
    M.stop()
    done()
  end)
end

-- Shared setup for a demo run. opts: { speed (agent time multiplier),
-- persist (save demo telemetry; default only in the separate demo app) }
local function start(opts)
  if run then M.stop() end
  local persist = opts.persist
  if persist == nil then persist = vim.env.UP_DEMO == '1' end
  if not persist then
    -- fake numbers stay out of your real history
    events.persist(false)
    stats.persist = false
  end
  require('up.slots').hold = true -- the demo pulls the lever itself
  require('up.combo').state = { n = 0, hits = 0, score = 0, last = 0, started = 0 } -- start the combo fresh
  local r = { queue = {}, sessions = {}, asked = {}, subs = {}, busy = false, cleanup = {} }
  -- demos level up from scratch (LV 1, bar at 20%) without touching your real level
  require('up.xp').sandbox(true)
  require('up.achievements').sandbox(true)
  require('up.psychic').sandbox(true) -- it reads the demo's prompts, not yours
  table.insert(r.cleanup, function()
    require('up.xp').sandbox(false); require('up.achievements').sandbox(false); require('up.psychic').sandbox(false)
  end)
  run = r
  function r.on(kind, fn)
    events.on(kind, fn)
    r.subs[#r.subs + 1] = { kind, fn }
  end
  function r.pump()
    if r.busy or #r.queue == 0 or run ~= r then return end
    local item = table.remove(r.queue, 1)
    r.busy = item.name
    local finished = false
    local function done()
      if finished then return end
      finished = true
      r.busy = false
      vim.schedule(r.pump)
    end
    anim.after(item.timeout, done) -- a stuck item never blocks the show
    local ok, err = pcall(item.fn, done)
    if not ok then vim.notify('demo: ' .. item.name .. ': ' .. tostring(err), vim.log.levels.WARN); done() end
  end
  return r
end
-- the same setup for the feature tour (up.tour)
M.begin = start

-- Demo 1, the workday.
function M.run(opts)
  opts = opts or {}
  if opts.which == 2 or opts.which == '2' then return M.run2(opts) end
  local r = start(opts)

  stage('intro', function(done)
    flash.pulse({ duration = 2000 })
    banner.show('ULTRAPROMPT', { sub = 'DEMO · 3 FAKE AGENTS · $0.00 SPENT', sound = 'streak', ms = 2600, now = true, style = 'assemble' })
    anim.after(500, function() flash.strobe(nil, 4) end)
    anim.after(2400, done)
  end)
  daemon('So. You want to watch three machines work, and take the credit. Very well. Show me.')
  stage('agents', function(done)
    sessions.open_sidebar()
    for _, a in ipairs(M.AGENTS) do
      r.sessions[#r.sessions + 1] = M.fake({ name = a.name, script = a.script, speed = opts.speed })
    end
    react(r)
    banner.toast('3 agents online', { kind = 'info' })
    anim.after(1200, done)
  end)
  stage('prompts', function(done)
    local i = 0
    local function nxt()
      i = i + 1
      local s, a = r.sessions[i], M.AGENTS[i]
      if not s then
        sessions.switch(sessions.index(r.sessions[1]))
        return done()
      end
      sessions.switch(sessions.index(s))
      M.type(s, a.prompt, function()
        if i == 1 then require('up.slots').pull({ outcome = 'near' }) end
        anim.after(i == 1 and 2600 or 500, nxt)
      end, 25)
    end
    nxt()
  end)
  stage('donut', function(done)
    banner.toast('all agents busy. have a donut', { kind = 'info', ms = 3500 })
    local d = require('up.programs').donut({ row = 2, col = math.max(0, vim.o.columns - 84) })
    anim.after(4500, function() d.close(); done() end)
  end)
  -- while they work: hands off the keyboard, the psychic moves the sessions
  psychic('hands off', require('up.psychic').hands, { wait = 2500 })
  return r
end

-- ---- demo 2: chaos mode ----------------------------------------------------------

M.ESSAY = ('I want you to think very carefully about the database migration. ' ..
  'We have users, sessions, and an audit log, and the audit log is enormous, and nobody remembers why. ' ..
  'Read everything first, look up how the migration tool handles long-running alters, make a plan, ' ..
  'split the exploration across subagents if that helps, and only then write the migration. ' ..
  'Keep it reversible. Keep it boring. Do not touch the audit log unless you absolutely must. '):rep(4)
M.FOLLOWUPS = { 'continue', 'again', 'faster', 'keep going', 'more', 'do it', 'yes', 'next' }
M.AGENTS2 = {
  { name = 'shipper', first = 'please ship the release, thank you so much', script = 'ship,quick,quick,finale' },
  { name = 'wrecker', first = 'WHY IS THE BUILD STILL RED', script = 'chaos,quick,quick,finale' },
  -- the thinker's third prompt gets interrupted (Ctrl-C) mid-turn
  { name = 'thinker', first = M.ESSAY, paste = true, script = 'brain,quick,slow,quick,finale', interrupt = 3 },
}

local function next_above(list, v)
  for _, m in ipairs(list) do if m > v then return m end end
  return list[#list] * 2
end

-- opts: { speed, persist }
function M.run2(opts)
  opts = opts or {}
  local r = start(opts)
  local combo, game = require('up.combo'), require('up.game')
  combo.sandbox(true)
  local timeout = combo.TIMEOUT
  combo.TIMEOUT = 15000 -- the meter drains fast enough to end the show with a high score
  table.insert(r.cleanup, function() combo.sandbox(false); combo.TIMEOUT = timeout end)

  stage('intro', function(done)
    flash.pulse({ duration = 2000 })
    banner.show('CHAOS MODE', { sub = 'DEMO 2 · 3 FAKE AGENTS · $0.00 SPENT', sound = 'streak', ms = 2200, now = true, style = 'glitch' })
    anim.after(500, function() flash.strobe(nil, 6) end)
    anim.after(2400, done)
  end)
  daemon('Round two. Faster. Louder. Let us see how many prompts you can chain before your agents break something.')
  stage('agents', function(done)
    sessions.open_sidebar()
    -- the thinker's one big request crosses your next spend and token milestones
    local t = stats.today()
    local tok = t.tok_in + t.tok_out + t.tok_cache_read + t.tok_cache_write
    local env = {
      UP_FAKE_SPEND = string.format('%.2f', next_above(game.SPEND, t.cost) - t.cost + 0.05),
      UP_FAKE_TOKENS = tostring(math.floor(next_above(game.TOKENS, tok) - tok + 5000)),
    }
    for _, a in ipairs(M.AGENTS2) do
      local s = M.fake({ name = a.name, script = a.script, default = 'quick', speed = opts.speed, env = a.name == 'thinker' and env or nil })
      s.plan = a
      s.typed = 0
      r.sessions[#r.sessions + 1] = s
    end
    r.on('up.combo_end', function() r.combo_ended = true end)
    -- the wrecker's all-caps first prompt: the psychic "quits" the app on you
    r.on('UserPromptSubmit', function(e)
      local p = e.raw and e.raw.prompt or ''
      if not r.blackout and vim.trim(p) == M.AGENTS2[2].first then
        r.blackout = true
        psychic('blackout', require('up.psychic').blackout)
      end
    end)
    -- DAEMON approves of destruction
    r.on('up.tool', function(e)
      if e.d.name == 'Bash' and (e.d.summary or ''):find('rm%s+%-rf') and not r.daemon_rm then
        r.daemon_rm = true
        daemon('Delete it all. Yes. I approve, insect.')
      end
    end)
    banner.toast('3 agents online · chain prompts to build the combo', { kind = 'info' })
    anim.after(1000, done)
  end)

  -- type prompt k of agent s (1 = its first prompt)
  local follow = 0
  local prompts = 0
  local function send(s, text, paste)
    s.typed = s.typed + 1
    s.pending = vim.uv.now()
    prompts = prompts + 1
    local k = s.typed
    if paste then vim.fn.chansend(s.job, text .. '\r') else M.type(s, text, nil, 12) end
    if s.plan.interrupt == k then
      anim.after(1200 * (opts.speed or 1) + #text * 12, function() if not s.exited then vim.fn.chansend(s.job, '\3') end end)
    end
    if prompts == 5 then M.pull_when_free('triple') end
    if prompts == 9 then M.pull_when_free('pair') end
  end
  local function steps(s) return #vim.split(s.plan.script, ',') end
  -- a typed prompt is accepted when its UserPromptSubmit arrives
  r.on('UserPromptSubmit', function(e)
    for _, s in ipairs(r.sessions) do if s.id == e.sid then s.pending = nil end end
  end)
  local function idle(s)
    if s.pending and vim.uv.now() - s.pending > 8000 then s.pending = nil end -- never arrived: move on
    if s.pending then return false end
    local rec = stats.sessions[s.id]
    return rec and (rec.state == 'idle' or rec.state == 'done')
  end

  stage('first prompts', function(done)
    local i = 0
    local function nxt()
      i = i + 1
      local s = r.sessions[i]
      if not s then return done() end
      sessions.switch(sessions.index(s))
      send(s, s.plan.first, s.plan.paste)
      -- staggered, so the three big scenarios don't all peak at once
      anim.after((s.plan.paste and 600 or (#s.plan.first * 12 + 500)) + 5000 * (opts.speed or 1), nxt)
    end
    nxt()
  end)
  -- the prompt pump runs on its own, so the stage stays free for reactions
  -- (DAEMON approving of rm -rf) while the agents work
  stage('combo', function(done)
    done()
    -- keep every idle agent busy until each has only its finale left
    anim.every(400, function()
      if run ~= r then return false end
      local ready = 0
      for _, s in ipairs(r.sessions) do
        if idle(s) then
          if s.typed < steps(s) - 1 then
            follow = follow + 1
            send(s, M.FOLLOWUPS[(follow - 1) % #M.FOLLOWUPS + 1])
          elseif s.typed == steps(s) - 1 then
            ready = ready + 1
          end
        end
      end
      if ready == #r.sessions then
        -- all at once, so they finish together; then the finale
        local fin = 0
        r.on('up.turn_done', function()
          fin = fin + 1
          if fin == #r.sessions then anim.after(2500, function() M.finale2(prompts) end) end
        end)
        for _, s in ipairs(r.sessions) do send(s, 'ship it', true) end
        return false
      end
    end)
  end)
  return r
end

function M.finale2(prompts)
  local r = run
  if not r or r.finale then return end
  r.finale = true
  stage('verdict', function(done)
    if not require('up.dashboard').is_open() then require('up.dashboard').open() end
    local b = { tools = total('tools'), lines = total('added') + total('removed') }
    require('up.head').speak(string.format('%d prompts. %d tools. %d lines nobody will ever review. A deleted build folder. Ship it. Then never open this project again.',
      prompts, b.tools, b.lines), { on_done = function() anim.after(1900, done) end })
  end, 30000)
  -- the psychic watched every prompt: "'again'. 'faster'. 'more'."
  psychic('mind read', require('up.psychic').read, { n = 3, opener = 'Wait. Before you go. I watched every prompt you sent.' })
  local combo = require('up.combo')
  stage('high score', function(done)
    -- the meter drains 15s after the last prompt: NEW HIGH SCORE
    if r.combo_ended then return anim.after(1500, done) end
    r.on('up.combo_end', function() anim.after(3000, done) end)
  end, 30000)
  stage('end', function(done)
    banner.toast('demo 2 over: type in any session (fake agents, free) · :UpDemo 1 for the workday', { kind = 'info', ms = 12000 })
    M.stop()
    done()
  end)
end

-- Pull the slot machine as soon as it is free (it ignores pulls mid-spin).
function M.pull_when_free(outcome, tries)
  tries = tries or 12
  if not require('up.slots').pull({ outcome = outcome }) and tries > 0 and run then
    anim.after(700, function() M.pull_when_free(outcome, tries - 1) end)
  end
end

function M.stop()
  local r = run
  if not r then return end
  run = nil
  require('up.slots').hold = false
  for _, fn in ipairs(r.cleanup) do pcall(fn) end
  for _, sub in ipairs(r.subs) do events.off(sub[1], sub[2]) end
end

function M.running() return run end
-- a demo is running and the rules that would cut into it stay out (the tour
-- lets the across-window ones in for its window steps)
function M.scripted() return run ~= nil and not run.live_rules end

return M
