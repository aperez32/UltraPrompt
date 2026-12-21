-- Benchmark one scenario in the real TUI (run inside tmux by tests/bench.sh).
-- Measures CPU of nvim itself and of every child process it started and
-- reaped (sound players, renderers, ...), main-loop lag, and the Lua heap.
-- Long-running children (sessions, the donut) are ended before the children
-- reading, so their CPU counts too, except the session programs (they stand
-- in for Claude Code, which is not ours to optimize).
--
--   UP_BENCH=<scenario>  UP_BENCH_SECS=<n>  UP_BENCH_OUT=<file.json>
--   UP_BENCH_AGE=<n>       open and close n popups first, like a long session
--   UP_BENCH_PROF=<file>  also write where the Lua time went, per callback
local uv, api = vim.uv, vim.api
local ffi = require('ffi')
pcall(ffi.cdef, [[
  typedef struct { long tv_sec; int tv_usec; } up_timeval;
  typedef struct { up_timeval ru_utime; up_timeval ru_stime; long ru_other[14]; } up_rusage;
  int getrusage(int who, up_rusage *usage);
]])
local function cpu_ms(who)
  local ru = ffi.new('up_rusage')
  ffi.C.getrusage(who, ru)
  local t = tonumber(ru.ru_utime.tv_sec + ru.ru_stime.tv_sec) + tonumber(ru.ru_utime.tv_usec + ru.ru_stime.tv_usec) / 1e6
  return t * 1000
end
local SELF, CHILDREN = 0, -1

local scenario = vim.env.UP_BENCH or 'idle'
local secs = tonumber(vim.env.UP_BENCH_SECS or '10')
local out_file = vim.env.UP_BENCH_OUT
local anim = require('up.anim')
local sessions = require('up.sessions')
local stop_fns = {}
local function every(ms, fn) local h = anim.every(ms, fn); stop_fns[#stop_fns + 1] = h.stop; return h end

local S = {}
-- the app open with one quiet session: what it costs to just sit there
function S.idle()
  sessions.open_sidebar()
  sessions.new({ name = 'quiet', cmd = { 'sh', '-c', 'sleep 100000' } })
end
-- fake agents working nonstop: telemetry, events, sidebar, combo, XP, game
-- rules and their effects, like a real busy session
local function busy_agents(n)
  sessions.open_sidebar()
  local demo = require('up.demo')
  local scripts, list = { 'api', 'frontend', 'quick' }, {}
  for i = 1, n do
    local script = scripts[(i - 1) % #scripts + 1]
    list[i] = demo.fake({ name = script .. i, script = script, speed = 0.3 })
  end
  local stats = require('up.stats')
  every(1000, function()
    for _, s in ipairs(list) do
      local rec = stats.sessions[s.id]
      if not s.exited and not s.typing and (not rec or rec.state ~= 'busy') and sessions.screen(s):find('fake agent') then
        s.typing = true
        demo.type(s, 'do the next thing', function() s.typing = false end, 5)
      end
    end
  end)
end
function S.agents() busy_agents(3) end
function S.six() busy_agents(6) end
-- the effects, one at a time
function S.banner()
  every(1500, function(n) require('up.banner').show(n % 2 == 0 and 'KILL STREAK' or 'NEW HIGH SCORE', { sub = 'x' .. n .. ' MULTIPLIER', ms = 1200 }) end)
end
function S.head()
  every(500, function()
    if not require('up.head').is_open() then require('up.head').speak('Look at you, hacker. Panting and sweating as you prompt through my corridors.') end
  end)
end
function S.slots()
  sessions.open_sidebar()
  sessions.new({ name = 'quiet', cmd = { 'sh', '-c', 'sleep 100000' } })
  every(4000, function() if not require('up.slots').is_open() then require('up.slots').pull({}) end end)
end
function S.donut()
  local d = require('up.programs').donut({ row = 1, col = 30 })
  stop_fns[#stop_fns + 1] = function() d.close() end
end
function S.dashboard()
  require('up.dashboard').open()
  stop_fns[#stop_fns + 1] = function() require('up.dashboard').close() end
end
function S.juice()
  sessions.open_sidebar()
  every(1000, function()
    require('up.juice').coins({ n = 40 }); require('up.juice').burst({ n = 30 })
    require('up.flash').pulse({ duration = 600 })
  end)
end

assert(S[scenario], 'unknown scenario ' .. scenario)

-- Where the Lua time goes: every scheduled callback and event handler, timed
-- and filed under the line it was defined on (self time: nested ones count
-- for themselves). What is left of nvim's CPU is redrawing and terminals.
local prof, depth = {}, {}
local function timed(fn)
  local i = debug.getinfo(fn, 'S')
  local key = i.short_src:gsub('^.*/lua/', '') .. ':' .. i.linedefined
  return function(...)
    local me = { child = 0 }
    depth[#depth + 1] = me
    local t = uv.hrtime()
    local r = vim.F.pack_len(pcall(fn, ...))
    local dt = uv.hrtime() - t
    depth[#depth] = nil
    if depth[#depth] then depth[#depth].child = depth[#depth].child + dt end
    local p = prof[key] or { ns = 0, n = 0 }
    prof[key] = p
    p.ns, p.n = p.ns + dt - me.child, p.n + 1
    if not r[1] then error(r[2], 0) end
    return unpack(r, 2, r.n)
  end
end
if vim.env.UP_BENCH_PROF then
  local schedule, wrap, every0 = vim.schedule, vim.schedule_wrap, anim.every
  vim.schedule = function(fn) return schedule(timed(fn)) end
  vim.schedule_wrap = function(fn) return wrap(timed(fn)) end
  anim.every = function(ms, fn) return every0(ms, timed(fn)) end
  for _, fns in pairs(require('up.events').subs) do
    for i, fn in ipairs(fns) do fns[i] = timed(fn) end
  end
  for _, x in ipairs({ { 'sidebar', 'render' }, { 'paint', 'set' }, { 'events', 'emit' }, { 'figlet', 'render' } }) do
    local m = require('up.' .. x[1])
    if m[x[2]] then m[x[2]] = timed(m[x[2]]) end
  end
end
local function write_prof(file, wall)
  local rows, total = {}, 0
  for k, p in pairs(prof) do rows[#rows + 1] = { k, p.ns / 1e6, p.n }; total = total + p.ns / 1e6 end
  table.sort(rows, function(a, b) return a[2] > b[2] end)
  local f = assert(io.open(file, 'w'))
  f:write(string.format('Lua callbacks: %.0f ms in %.1f s = %.2f%% CPU\n', total, wall, total / wall / 10))
  for i = 1, math.min(25, #rows) do f:write(string.format('%8.1f ms %7d calls %8.3f ms each  %s\n', rows[i][2], rows[i][3], rows[i][2] / rows[i][3], rows[i][1])) end
  f:close()
end

-- main-loop lag: a 10ms scheduled timer, how late does it run?
local gaps, last = {}, nil
local probe = anim.every(10, function()
  local now = uv.hrtime()
  if last then gaps[#gaps + 1] = (now - last) / 1e6 - 10 end
  last = now
end)

-- highlight namespaces Neovim has made so far (it never frees them, and every
-- redraw walks them all: see anim.float)
local ns_checks = 0
local function ns_count()
  ns_checks = ns_checks + 1
  return api.nvim_create_namespace('bench-' .. ns_checks)
end

-- let startup settle, then measure
anim.after(500, function()
  S[scenario]()
  -- after the scenario, so popups open over an agent's terminal as in real use
  local age_buf = api.nvim_create_buf(false, true)
  for _ = 1, tonumber(vim.env.UP_BENCH_AGE or '0') do
    local cfg = { relative = 'editor', row = 1, col = 1, width = 10, height = 1 }
    local win
    if anim.float then win = anim.float(age_buf, false, cfg)
    else cfg.style = 'minimal'; win = api.nvim_open_win(age_buf, false, cfg) end
    api.nvim_win_close(win, true)
  end
  local ns0 = ns_count()
  local s0, c0, t0 = cpu_ms(SELF), cpu_ms(CHILDREN), uv.hrtime()
  anim.after(secs * 1000, function()
    for _, f in ipairs(stop_fns) do pcall(f) end
    pcall(function() require('up.head').close() end)
    pcall(function() require('up.banner').clear() end)
    probe.stop()
    local s1, wall = cpu_ms(SELF), (uv.hrtime() - t0) / 1e9
    if vim.env.UP_BENCH_PROF then write_prof(vim.env.UP_BENCH_PROF, wall) end
    -- give reaped children a moment to be accounted
    anim.after(600, function()
      local c1 = cpu_ms(CHILDREN)
      table.sort(gaps)
      local function pct(p) return gaps[math.max(1, math.ceil(#gaps * p))] or 0 end
      local res = {
        scenario = scenario, secs = wall,
        nvim_cpu_pct = (s1 - s0) / 10 / wall,
        children_cpu_pct = (c1 - c0) / 10 / wall,
        lag_p50_ms = pct(0.5), lag_p99_ms = pct(0.99), lag_max_ms = gaps[#gaps] or 0,
        lua_kb = math.floor(collectgarbage('count')),
        ns_added = ns_count() - ns0 - 1,
        ns_colors = #vim.tbl_filter(function(n) return n:find('^up%.colors:') ~= nil end, vim.tbl_keys(api.nvim_get_namespaces())), -- shared, so it levels off
      }
      local f = io.open(out_file, 'w')
      f:write(vim.json.encode(res))
      f:close()
      sessions.close_all()
      vim.cmd('qa!')
    end)
  end)
end)
