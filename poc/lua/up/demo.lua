-- The demo: three fake agents (tools/fake_agent.py) do scripted work while
-- everything we have reacts to their telemetry: sidebar cards, alerts,
-- banners, sounds, flashes, the slot machine, the donut, DAEMON, the
-- wingman and the dashboard. No model, no tokens. :UpDemo, or `poc/ultraprompt --demo`.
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
    cmd = { 'python3', '-I', root .. '/tools/fake_agent.py' },
    env = { UP_FAKE_NAME = opts.name or 'fake', UP_FAKE_SCRIPT = opts.script or '', UP_FAKE_SPEED = tostring(opts.speed or 1) },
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
    elseif failed[e.sid] then
      failed[e.sid] = nil
      big('GREEN', 'tests pass · ' .. name_of(e.sid), 'combo', 1600)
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
    banner.show('KILL STREAK', { sub = string.format('3 AGENTS · %d TOOLS · +%d −%d', tools, added, removed), sound = 'streak', ms = 2400 })
    anim.after(2600, done)
  end)
  daemon(string.format('Three agents. %d tools. %d lines. And you did not write a single one. I am almost impressed.', tools, added + removed))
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

-- opts: { speed (agent time multiplier), persist (save demo telemetry; default
-- only in the separate demo app) }
function M.run(opts)
  opts = opts or {}
  if run then M.stop() end
  local persist = opts.persist
  if persist == nil then persist = vim.env.UP_DEMO == '1' end
  if not persist then
    -- fake numbers stay out of your real history
    events.persist(false)
    stats.persist = false
  end
  require('up.slots').hold = true -- the demo pulls the lever itself
  local r = { queue = {}, sessions = {}, asked = {}, subs = {}, busy = false }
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

  stage('intro', function(done)
    flash.pulse({ duration = 2000 })
    banner.show('ULTRAPROMPT', { sub = 'DEMO · 3 FAKE AGENTS · $0.00 SPENT', sound = 'streak', ms = 2200 })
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
  return r
end

function M.stop()
  local r = run
  if not r then return end
  run = nil
  require('up.slots').hold = false
  for _, sub in ipairs(r.subs) do events.off(sub[1], sub[2]) end
end

function M.running() return run end

return M
