-- Sound: synthesized sound effects (written once as WAV files, played by one
-- small player process, or afplay without it) and a spoken announcer (`say`
-- with a hardcoded voice).
--
-- Everything runs in child processes with kill timeouts, so a hung player
-- can never block the editor. Never enumerate voices (`say -v '?'`
-- can hang); the voice is fixed with one fallback to the system default.

local uv = vim.uv
local M = {}

M.muted = os.getenv('UP_MUTE') == '1'
M.voice = 'Zarvox'
M.volume = 0.6
M.max_voices = 6 -- concurrent effects
-- Busy agents make many tool calls a second: ticks get two of the voices, so
-- the rest stay free for sounds that matter (a jackpot).
M.max_ticks = 2

local RATE = 22050
local active, ticks = 0, 0
local speech = nil -- current `say` process

local function sfx_dir()
  local dir = vim.fn.stdpath('cache') .. '/ultraprompt/sfx'
  vim.fn.mkdir(dir, 'p')
  return dir
end

-- ---- synthesis --------------------------------------------------------------

local function le(n, bytes)
  local t = {}
  for i = 1, bytes do
    t[i] = string.char(n % 256)
    n = math.floor(n / 256)
  end
  return table.concat(t)
end

-- samples: floats in [-1, 1] -> 16-bit mono PCM WAV
function M.wav(samples)
  local parts = {}
  for i = 1, #samples do
    local v = math.floor(math.max(-1, math.min(1, samples[i])) * 32767 + 0.5)
    if v < 0 then v = v + 65536 end
    parts[i] = string.char(v % 256, math.floor(v / 256))
  end
  local data = table.concat(parts)
  return 'RIFF' .. le(36 + #data, 4) .. 'WAVEfmt ' .. le(16, 4) .. le(1, 2) .. le(1, 2)
    .. le(RATE, 4) .. le(RATE * 2, 4) .. le(2, 2) .. le(16, 2) .. 'data' .. le(#data, 4) .. data
end

local function square(ph) return (ph % 1) < 0.5 and 1 or -1 end
local function saw(ph) return 2 * (ph % 1) - 1 end
local function sine(ph) return math.sin(2 * math.pi * ph) end

local function synth(dur, fn)
  local n, out = math.floor(dur * RATE), {}
  for i = 0, n - 1 do out[i + 1] = fn(i / RATE, i / n) end
  return out
end

-- exponential frequency sweep with a decaying envelope
local function sweep(dur, f0, f1, wave, vol)
  local ph = 0
  return synth(dur, function(_, p)
    ph = ph + f0 * (f1 / f0) ^ p / RATE
    return wave(ph) * vol * (1 - p)
  end)
end

-- note sequence: { {freq, dur}, ... }
local function seq(notes, wave, vol)
  local out = {}
  for _, nd in ipairs(notes) do
    local ph = 0
    for _, v in ipairs(synth(nd[2], function(_, p)
      ph = ph + nd[1] / RATE
      return wave(ph) * vol * math.min(1, (1 - p) * 5)
    end)) do out[#out + 1] = v end
  end
  return out
end

M.effects = {
  blip = function() return sweep(0.06, 880, 1760, square, 0.25) end,
  zap = function() return sweep(0.25, 1600, 120, saw, 0.35) end,
  coin = function() return seq({ { 988, 0.07 }, { 1319, 0.3 } }, square, 0.25) end,
  combo = function() return seq({ { 1047, 0.06 }, { 1319, 0.06 }, { 1568, 0.06 }, { 2093, 0.2 } }, square, 0.22) end,
  alarm = function() return seq({ { 900, 0.12 }, { 600, 0.12 }, { 900, 0.12 }, { 600, 0.12 } }, square, 0.3) end,
  streak = function()
    local ph = 0
    return synth(0.6, function(t, p)
      ph = ph + 300 * 8 ^ p / RATE
      return saw(ph) * 0.3 * (0.6 + 0.4 * sine(t * 18)) * math.min(1, (1 - p) * 3)
    end)
  end,
  boom = function()
    local ph = 0
    return synth(0.7, function(_, p)
      ph = ph + 55 / RATE
      return ((math.random() * 2 - 1) * 0.5 + sine(ph) * 0.6) * (1 - p) ^ 3
    end)
  end,
  -- slot machine
  lever = function()
    local ph = 0
    return synth(0.18, function(_, p)
      ph = ph + (180 - 120 * p) / RATE
      return (square(ph) * 0.3 + (math.random() * 2 - 1) * 0.25 * (1 - p)) * (1 - p) ^ 2
    end)
  end,
  spin = function() -- a train of reel clicks
    return synth(1.8, function(t, p)
      local c = (t * 26) % 1
      return (c < 0.08 and (math.random() * 2 - 1) * 0.35 or 0) * (1 - p * 0.3)
    end)
  end,
  stop = function()
    local ph = 0
    return synth(0.09, function(_, p)
      ph = ph + 140 / RATE
      return (sine(ph) * 0.6 + (math.random() * 2 - 1) * 0.3) * (1 - p) ^ 3
    end)
  end,
  tension = function() return sweep(1.1, 220, 1100, saw, 0.18) end,
  win = function() return seq({ { 523, 0.08 }, { 659, 0.08 }, { 784, 0.08 }, { 1047, 0.08 }, { 784, 0.08 }, { 1047, 0.3 } }, square, 0.22) end,
  jackpot = function()
    local notes = {}
    for i = 1, 14 do notes[#notes + 1] = { i % 2 == 0 and 1568 or 2093, 0.07 } end
    notes[#notes + 1] = { 2637, 0.5 }
    return seq(notes, square, 0.2)
  end,
  womp = function()
    local ph = 0
    return synth(0.9, function(t, p)
      local f = p < 0.45 and 233 - 20 * (p / 0.45) or 196 - 40 * ((p - 0.45) / 0.55)
      ph = ph + f / RATE
      local gap = (p > 0.42 and p < 0.48) and 0 or 1
      return saw(ph) * 0.28 * gap * (0.7 + 0.3 * sine(t * 6))
    end)
  end,
  levelup = function()
    local notes = {}
    for _, f in ipairs({ 523, 659, 784, 1047, 784, 1047, 1319, 1568 }) do notes[#notes + 1] = { f, 0.06 } end
    notes[#notes + 1] = { 2093, 0.45 }
    return seq(notes, square, 0.22)
  end,
  achieve = function() -- a two-note console chime with a sparkle
    local out = seq({ { 1319, 0.09 }, { 1976, 0.32 } }, sine, 0.3)
    local ph = 0
    for i, v in ipairs(synth(0.25, function(_, p) ph = ph + 3951 / RATE; return sine(ph) * 0.08 * (1 - p) end)) do
      out[i] = (out[i] or 0) + v
    end
    return out
  end,
  thud = function()
    local ph = 0
    return synth(0.15, function(_, p) ph = ph + 70 / RATE; return sine(ph) * 0.35 * (1 - p) ^ 2 end)
  end,
  -- the Elder Spiral arrives: a soft major-ninth chord swelling out of nothing,
  -- with a slow shimmer on top
  cosmos = function()
    local freqs = { 130.81, 196.0, 261.63, 329.63, 493.88, 587.33 } -- C G C E B D
    local phs = { 0, 0, 0, 0, 0, 0 }
    return synth(2.6, function(t, p)
      local v = 0
      for i, f in ipairs(freqs) do
        phs[i] = phs[i] + f * (1 + 0.003 * math.sin(t * (2 + i))) / RATE
        v = v + sine(phs[i]) / #freqs
      end
      local env = math.min(1, p / 0.45) * (1 - p) ^ 1.5
      return v * 0.5 * env * (0.85 + 0.15 * math.sin(t * 11))
    end)
  end,
}

-- Rising pentatonic notes: note1..note16 for combo steps, tick1..tick16
-- (short, soft) for tool calls. Any run of them sounds like a climb.
local PENTA = { 0, 2, 4, 7, 9 }
function M.pitch(i)
  local octave, deg = math.floor((i - 1) / 5), (i - 1) % 5
  return 523.25 * 2 ^ ((octave * 12 + PENTA[deg + 1]) / 12)
end
for i = 1, 16 do
  M.effects['note' .. i] = function() return seq({ { M.pitch(i), 0.05 }, { M.pitch(i + 2), 0.16 } }, square, 0.2) end
  M.effects['tick' .. i] = function()
    local ph, f = 0, M.pitch(i + 2)
    return synth(0.045, function(_, p) ph = ph + f / RATE; return sine(ph) * 0.18 * (1 - p) end)
  end
end

function M.path(name)
  local p = sfx_dir() .. '/' .. name .. '.wav'
  if not uv.fs_stat(p) then
    local gen = assert(M.effects[name], 'unknown sound: ' .. name)
    local f = assert(io.open(p, 'wb'))
    f:write(M.wav(gen()))
    f:close()
  end
  return p
end

-- ---- processes --------------------------------------------------------------

-- Spawn a detached process with a kill timeout. on_exit(code, ms) is called on
-- the main loop.
local function run(cmd, args, timeout_ms, on_exit)
  local t0 = uv.hrtime()
  local timer = uv.new_timer()
  local handle
  handle = uv.spawn(cmd, { args = args, stdio = { nil, nil, nil } }, function(code)
    timer:stop()
    timer:close()
    handle:close()
    if on_exit then
      local ms = (uv.hrtime() - t0) / 1e6
      vim.schedule(function() on_exit(code, ms) end)
    end
  end)
  if not handle then
    timer:close()
    if on_exit then vim.schedule(function() on_exit(-1, 0) end) end
    return nil
  end
  timer:start(timeout_ms, 0, function()
    if not handle:is_closing() then handle:kill('sigkill') end
  end)
  return handle
end

-- ---- the player (programs/sfx.c) ----------------------------------------------
-- One process that keeps the effects in memory and mixes them. afplay is a
-- process per sound: ~35ms of CPU and ~0.9s alive even for a 45ms tick. It
-- starts with the first sound and ends with us (its stdin closes). Whatever it
-- can't play goes to afplay, and after MAX_CRASHES so does everything.

M.MAX_CRASHES = 3
M.STUCK_MS = 5000 -- no effect is this long
M.crashes = 0
function M.player_bin() return require('up').root .. '/.deps/sfx/sfx' end

local player = nil -- { handle, stdin, stdout, timer, jobs = { [id] = { path, volume, on_exit, t0 } } }
local last_id = 0
function M.player_pid() return player and player.handle:get_pid() end

local function afplay(job) return run('afplay', { job.path, '-v', tostring(job.volume) }, 5000, job.on_exit) end

local function finish(p, id, played)
  local job = p.jobs[id]
  if not job then return end
  p.jobs[id] = nil
  local ms = (uv.hrtime() - job.t0) / 1e6
  if played then vim.schedule(function() job.on_exit(0, ms) end)
  elseif ms < 1000 then afplay(job)
  else vim.schedule(function() job.on_exit(-1, ms) end) end -- too late to be worth hearing
end

local function start_player()
  if player or M.crashes >= M.MAX_CRASHES or not uv.fs_stat(M.player_bin()) then return player end
  local p = { stdin = uv.new_pipe(false), stdout = uv.new_pipe(false), timer = uv.new_timer(), jobs = {} }
  p.handle = uv.spawn(M.player_bin(), { args = {}, stdio = { p.stdin, p.stdout, nil } }, function()
    if player == p then player = nil end
    M.crashes = M.crashes + 1 -- it only ends by itself when we do
    for _, h in ipairs({ p.handle, p.stdin, p.stdout, p.timer }) do if not h:is_closing() then h:close() end end
    for _, id in ipairs(vim.tbl_keys(p.jobs)) do finish(p, id, false) end
  end)
  if not p.handle then
    M.crashes = M.crashes + 1
    p.stdin:close(); p.stdout:close(); p.timer:close()
    return nil
  end
  local buf = ''
  p.stdout:read_start(function(_, data)
    if not data then return end
    buf = buf .. data
    for line in buf:gmatch('([^\n]*)\n') do
      local what, id = line:match('^(%a+) (%d+)$')
      if id then finish(p, tonumber(id), what == 'done') end
    end
    buf = buf:match('[^\n]*$')
  end)
  player = p
  return p
end

-- A sound still not finished after STUCK_MS: the player hangs, end it.
local function watch_player(p)
  if p.timer:is_closing() or p.timer:is_active() then return end
  p.timer:start(M.STUCK_MS, 0, function()
    local waiting = false
    for _, job in pairs(p.jobs) do
      if (uv.hrtime() - job.t0) / 1e6 >= M.STUCK_MS - 50 then return p.handle:kill('sigkill') end
      waiting = true
    end
    if waiting then watch_player(p) end
  end)
end

-- Play a sound effect. opts: { volume, force (play even when muted), on_exit }
function M.play(name, opts)
  opts = opts or {}
  if (M.muted and not opts.force) or active >= M.max_voices then return nil end
  local tick = name:find('^tick') and 1 or 0
  if tick == 1 and ticks >= M.max_ticks then return nil end
  active, ticks = active + 1, ticks + tick
  local job = { path = M.path(name), volume = opts.volume or M.volume, t0 = uv.hrtime(), on_exit = function(code, ms)
    active, ticks = active - 1, ticks - tick
    if opts.on_exit then opts.on_exit(code, ms) end
  end }
  local p = start_player()
  if not p then return afplay(job) end
  last_id = last_id + 1
  p.jobs[last_id] = job
  p.stdin:write(string.format('play %d %.3f %s\n', last_id, job.volume, job.path))
  watch_player(p)
  return job
end

-- ---- voice lines rendered ahead of time ----------------------------------------------
-- The release build renders every fixed line (M.voice_catalog) in the voice
-- and effect it is spoken in, into voices/<key>.m4a next to the app
-- (tools/voices.lua). A line found there plays as a file: no speech engine
-- delay, the intended voice on every Mac, and the Elder Spiral's effect
-- without Python. Lines built at runtime (with your numbers) are spoken live.

-- Everything that shapes how a line sounds, as a file name.
function M.voice_key(text, opts)
  opts = opts or {}
  local parts = { opts.fx or '', opts.voice or M.voice, tostring(opts.rate or ''), opts.fx and tostring(opts.fx_slow or 0.88) or '', text }
  return vim.fn.sha256(table.concat(parts, '|')):sub(1, 24)
end

function M.voices_dir() return require('up').root .. '/voices' end

-- The pre-rendered file for this line, or nil.
function M.bundled(text, opts)
  local p = M.voices_dir() .. '/' .. M.voice_key(text, opts) .. '.m4a'
  return uv.fs_stat(p) and p or nil
end

-- Every fixed line and how it is spoken: { { text, opts } }. Lines with a
-- %s (filled in at runtime) are left out.
function M.voice_catalog()
  local out = {}
  local function add(lines, opts)
    for _, t in ipairs(lines or {}) do
      if type(t) == 'string' and not t:find('%', 1, true) then out[#out + 1] = { text = t, opts = opts } end
    end
  end
  local game, galaxy, wingman, psychic = require('up.game'), require('up.galaxy'), require('up.wingman'), require('up.psychic')
  for _, lines in pairs(game.DAEMON_LINES) do add(lines, {}) end -- DAEMON: the default voice
  add(vim.tbl_values(game.DAEMON_LEVELS), {})
  local spiral = vim.tbl_extend('force', galaxy.FX, { voice = galaxy.VOICE, rate = galaxy.RATE })
  add(galaxy.LINES, spiral)
  add(galaxy.WATCH_LINES, spiral)
  add(galaxy.SHOUT_LINES, spiral)
  add(galaxy.IDLE_LINES, spiral)
  add(game.SLACK_DAEMON, {})
  add(wingman.LINES, { voice = wingman.VOICE, rate = 220 })
  add(psychic.HIT, { voice = psychic.VOICE, rate = psychic.RATE })
  add(psychic.MISS, { voice = psychic.VOICE, rate = psychic.RATE })
  return out
end

-- ---- speech through an effect (tools/voice_fx.py) ------------------------------------
-- A line is rendered once (say, then numpy/scipy) to a cached WAV keyed by
-- everything that shapes it, then played like any speech. M.prerender starts
-- that early (the Elder Spiral renders its lines while it spins in).
local fx_jobs = {} -- key -> callbacks waiting for that render
local function fx_file(text, opts)
  local key = vim.fn.sha256(table.concat({ opts.fx, opts.voice or '', tostring(opts.rate or ''), tostring(opts.fx_slow or ''), text }, '|'))
  local dir = vim.fn.stdpath('cache') .. '/ultraprompt/voice'
  vim.fn.mkdir(dir, 'p')
  return dir .. '/' .. key:sub(1, 24) .. '.wav'
end
local function fx_cmd() return require('up').root .. '/.deps/pyenv/bin/python', require('up').root .. '/tools/voice_fx.py' end
function M.fx_available()
  local py, tool = fx_cmd()
  return uv.fs_stat(py) ~= nil and uv.fs_stat(tool) ~= nil
end

-- Render `text` through opts.fx (cached); cb(path or nil) on the main loop.
function M.prerender(text, opts, cb)
  local pre = M.bundled(text, opts)
  if pre then
    if cb then vim.schedule(function() cb(pre) end) end
    return
  end
  local p = fx_file(text, opts)
  if uv.fs_stat(p) then
    if cb then vim.schedule(function() cb(p) end) end
    return
  end
  local job = fx_jobs[p]
  if job then
    if cb then job[#job + 1] = cb end
    return
  end
  job = { cb }
  fx_jobs[p] = job
  local py, tool = fx_cmd()
  local ok = pcall(vim.system, { py, '-I', tool, opts.fx, opts.voice or M.voice, tostring(opts.rate or 175), tostring(opts.fx_slow or 0.88), p, text },
    { timeout = 30000 }, vim.schedule_wrap(function(r)
      fx_jobs[p] = nil
      local got = r.code == 0 and uv.fs_stat(p) and p or nil
      for _, f in ipairs(job) do f(got) end
    end))
  if not ok then
    fx_jobs[p] = nil
    if cb then vim.schedule(function() cb(nil) end) end
  end
end

-- Speak text. Interrupts any current speech. opts: { voice (a fixed name,
-- never looked up), out (render to file instead of speaking), rate,
-- fx ('cosmic': through tools/voice_fx.py, falls back to the plain voice),
-- fx_slow, on_exit(code, ms) }. When muted (and not
-- rendering to a file) it fakes the duration so animations still run.
-- Voices have a rank (opts.priority, default 1; DAEMON is 2). A line never
-- cuts off a higher-ranked one: it waits until that one ends, and is dropped
-- if that takes more than M.WAIT_MS. Equal or higher rank interrupts.
M.WAIT_MS = 5000
local waiting = nil -- { text, opts, at }

function M.say(text, opts)
  opts = opts or {}
  local prio = opts.priority or 1
  if speech and (speech.priority or 1) > prio then
    waiting = { text = text, opts = opts, at = uv.now() } -- the latest one waits
    return nil
  end
  local done = opts.on_exit
  opts = vim.tbl_extend('force', opts, {
    on_exit = function(code, ms)
      if done then done(code, ms) end
      -- the line that waited for this one, if it isn't stale
      local w = waiting
      if w and not M.speaking() then
        waiting = nil
        if uv.now() - w.at <= M.WAIT_MS then M.say(w.text, w.opts) end
      end
    end,
  })
  M.stop_speech()
  if M.muted and not opts.out then
    local timer = uv.new_timer()
    local id = {}
    speech = { fake = timer, id = id, priority = prio, on_stop = opts.on_exit }
    timer:start(math.max(400, #text * 55), 0, function()
      timer:close()
      vim.schedule(function()
        if speech and speech.id == id then speech = nil end
        if opts.on_exit then opts.on_exit(0, 0) end
      end)
    end)
    return speech
  end
  -- rendered ahead of time: play the file (not when rendering to a file)
  local pre = not opts.out and M.bundled(text, opts)
  if pre then
    local id = {}
    local h = run('afplay', { pre }, 60000, function(code, ms)
      if speech and speech.id == id then speech = nil end
      if opts.on_exit then opts.on_exit(code, ms) end
    end)
    speech = { handle = h, id = id, priority = prio }
    return speech
  end
  if opts.fx and M.fx_available() then
    local id = {}
    speech = { id = id, priority = prio, on_stop = opts.on_exit } -- rendering already counts as speaking
    M.prerender(text, opts, function(p)
      if not (speech and speech.id == id) then return end -- stopped meanwhile
      if not p then -- the effect failed: the plain voice instead
        speech = nil
        return M.say(text, vim.tbl_extend('force', opts, { fx = false }))
      end
      if opts.out then -- render only
        local ok = uv.fs_copyfile(p, opts.out)
        speech = nil
        if opts.on_exit then opts.on_exit(ok and 0 or 1, 0) end
        return
      end
      local h = run('afplay', { p }, 60000, function(code, ms)
        if speech and speech.id == id then speech = nil end
        if opts.on_exit then opts.on_exit(code, ms) end
      end)
      speech = { handle = h, id = id, priority = prio }
    end)
    return speech
  end
  local function args(voice)
    local a = {}
    if voice then vim.list_extend(a, { '-v', voice }) end
    if opts.rate then vim.list_extend(a, { '-r', tostring(opts.rate) }) end
    if opts.out then vim.list_extend(a, { '-o', opts.out }) end
    a[#a + 1] = text
    return a
  end
  local id = {}
  local function start(voice)
    local h = run('say', args(voice), 20000, function(code, ms)
      -- Voice missing: fail fast, retry once with the system default voice.
      if code ~= 0 and voice and ms < 1500 then return start(nil) end
      if speech and speech.id == id then speech = nil end
      if opts.on_exit then opts.on_exit(code, ms) end
    end)
    speech = { handle = h, id = id, priority = prio }
  end
  start(opts.voice or M.voice)
  return speech
end

function M.speaking() return speech ~= nil end

function M.stop_speech()
  local s = speech
  speech = nil
  if not s then return end
  if s.fake and not s.fake:is_closing() then s.fake:stop(); s.fake:close() end
  if s.handle and not s.handle:is_closing() then s.handle:kill('sigterm') end -- its on_exit follows
  -- no process to end it (muted, or still rendering): tell whoever waits for
  -- the line, or a character that was cut off stands there forever
  if s.on_stop then vim.schedule(function() s.on_stop(1, 0) end) end
end

return M
