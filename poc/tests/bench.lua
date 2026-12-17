-- Benchmark one scenario in the real TUI (run inside tmux by tests/bench.sh).
-- Measures CPU of nvim itself and of every child process it started and
-- reaped (sound players, renderers, ...), main-loop lag, and the Lua heap.
-- Long-running children (sessions, the donut) are ended before the children
-- reading, so their CPU counts too, except the session programs (they stand
-- in for Claude Code, which is not ours to optimize).
--
--   UP_BENCH=<scenario>  UP_BENCH_SECS=<n>  UP_BENCH_OUT=<file.json>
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
-- three fake agents working nonstop: telemetry, events, sidebar, combo, XP,
-- game rules and their effects, like a real busy session
function S.agents()
  sessions.open_sidebar()
  local demo = require('up.demo')
  local list = {
    demo.fake({ name = 'api', script = 'api', speed = 0.3 }),
    demo.fake({ name = 'web', script = 'frontend', speed = 0.3 }),
    demo.fake({ name = 'ops', script = 'quick', speed = 0.3 }),
  }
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

-- main-loop lag: a 10ms scheduled timer, how late does it run?
local gaps, last = {}, nil
local probe = anim.every(10, function()
  local now = uv.hrtime()
  if last then gaps[#gaps + 1] = (now - last) / 1e6 - 10 end
  last = now
end)

-- let startup settle, then measure
anim.after(500, function()
  local s0, c0, t0 = cpu_ms(SELF), cpu_ms(CHILDREN), uv.hrtime()
  S[scenario]()
  anim.after(secs * 1000, function()
    for _, f in ipairs(stop_fns) do pcall(f) end
    pcall(function() require('up.head').close() end)
    pcall(function() require('up.banner').clear() end)
    probe.stop()
    local s1, wall = cpu_ms(SELF), (uv.hrtime() - t0) / 1e9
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
      }
      local f = io.open(out_file, 'w')
      f:write(vim.json.encode(res))
      f:close()
      sessions.close_all()
      vim.cmd('qa!')
    end)
  end)
end)
