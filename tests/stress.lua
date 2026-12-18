-- Stress test in the real TUI (run inside tmux by tests/stress.sh): two
-- sessions streaming output, the donut, DAEMON talking, banners, pulses and
-- strobes all at once. Measures main-loop lag and key latency.
local uv = vim.uv
local api = vim.api
local out_file = vim.env.UP_STRESS_OUT
local secs = tonumber(vim.env.UP_STRESS_SECS or '10')

local sessions = require('up.sessions')
sessions.open_sidebar()
local streamer = [[i=0; while :; do i=$((i+1)); printf '\033[38;5;%dm⏺\033[0m streaming line %d — Lorem ipsum dolor sit amet, consectetur adipiscing elit \033[1m+%d\033[0m\n' $((i%200+16)) $i $((i%40)); sleep 0.005; done]]
sessions.new({ name = 'stream-1', cmd = { 'sh', '-c', streamer } })
sessions.new({ name = 'stream-2', cmd = { 'sh', '-c', streamer } })

-- follow output like a user typing in the session (terminal mode)
api.nvim_set_current_win(sessions.main_win())
vim.cmd.startinsert()

local donut = require('up.programs').donut({ row = 1, col = 30 })
local anim = require('up.anim')

-- effects on repeat
local fx = anim.every(1500, function(n)
  require('up.flash').pulse({ duration = 1000, ms = 50 })
  if n % 2 == 1 then require('up.banner').show(n % 4 == 1 and 'KILL STREAK' or 'NEW HIGH SCORE', { sub = 'x' .. n .. ' MULTIPLIER', ms = 1200 }) end
  if n % 3 == 0 then require('up.flash').strobe(nil, 4, 50) end
  if not require('up.head').is_open() then require('up.head').speak('Look at you, hacker. Panting and sweating as you prompt through my corridors.') end
end)

-- main-loop lag: a 10ms timer, how late does it fire?
local lags, last = {}, uv.hrtime()
local probe = uv.new_timer()
probe:start(10, 10, function()
  local now = uv.hrtime()
  lags[#lags + 1] = (now - last) / 1e6 - 10
  last = now
end)
-- That timer runs on libuv directly; also measure scheduled (main-loop) lag:
local slags = {}
local sched = anim.every(10, function()
  slags[#slags + 1] = uv.hrtime()
end)

-- key latency: queue a key, time until its mapping runs
local key_lat, sent = {}, nil
vim.keymap.set({ 'n', 't' }, '<F12>', function()
  if sent then key_lat[#key_lat + 1] = (uv.hrtime() - sent) / 1e6; sent = nil end
end)
local keys = anim.every(150, function()
  if not sent then sent = uv.hrtime(); api.nvim_input('<F12>') end
end)

local function stats(t)
  table.sort(t)
  local sum = 0
  for _, v in ipairs(t) do sum = sum + v end
  local function pct(p) return t[math.max(1, math.ceil(#t * p))] or 0 end
  return { n = #t, mean = #t > 0 and sum / #t or 0, p50 = pct(0.5), p95 = pct(0.95), p99 = pct(0.99), max = t[#t] or 0 }
end

anim.after(secs * 1000 / 2, function()
  vim.fn.system({ 'sh', '-c', 'tmux capture-pane -p -t "$UP_TMUX" > "$UP_STRESS_OUT.screen" 2>/dev/null' })
end)

anim.after(secs * 1000, function()
  probe:stop()
  sched.stop()
  keys.stop()
  fx.stop()
  local gaps = {}
  for i = 2, #slags do gaps[#gaps + 1] = (slags[i] - slags[i - 1]) / 1e6 - 10 end
  local lines = {}
  for _, s in ipairs(sessions.list) do lines[#lines + 1] = #api.nvim_buf_get_lines(s.buf, 0, -1, false) end
  local res = {
    secs = secs,
    uv_timer_lag_ms = stats(lags),
    main_loop_lag_ms = stats(gaps),
    key_latency_ms = stats(key_lat),
    terminal_lines = lines,
  }
  local f = io.open(out_file, 'w')
  f:write(vim.json.encode(res))
  f:close()
  donut.close()
  sessions.close_all()
  vim.cmd('qa!')
end)
