-- Proof-of-concept checks for each effect, no Claude needed.
-- Run: tests/run features
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h') .. '/lib.lua')
local api = vim.api
local uv = vim.uv
vim.o.columns, vim.o.lines = 140, 45
local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, 'p')

local sound = require('up.sound')
-- the psychic shows up at random in the app; here it only appears when a test asks
do
  local game = require('up.game')
  game.PROPHECY_CHANCE, game.BLACKOUT_CHANCE, game.HANDS_CHANCE, game.READ_CHANCE = 0, 0, 0, 0
  game.SAGE_CHANCE, game.SAGE_MILESTONES = 0, {}
end

-- Everything a buffer shows: its text plus virtual text (particle layers and
-- the assemble banner draw with virtual text).
local function drawn(buf)
  local parts = { table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n') }
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
    for _, chunk in ipairs(m[4].virt_text or {}) do parts[#parts + 1] = chunk[1] end
  end
  local _, virt = require('up.paint').get(buf)
  for _, v in ipairs(virt) do parts[#parts + 1] = v[3] end
  return table.concat(parts, '\n')
end

-- Close every session a previous (maybe failed) test left behind.
local function fresh()
  local sessions = require('up.sessions')
  sessions.close_all()
  sessions.list, sessions.cur, sessions.by_id = {}, 0, {}
  if require('up.dashboard').is_open() then require('up.dashboard').close() end
  if require('up.demo').running() then require('up.demo').stop() end
end

-- A fresh day's totals for a demo or the tour: each run crosses the next
-- spend and token milestone, and after a few suite runs in one day the test
-- app's own totals are past the last one.
local function fresh_day()
  local d = require('up.stats').today()
  d.cost, d.tok_in, d.tok_out, d.tok_cache_read, d.tok_cache_write = 0, 0, 0, 0, 0
end

T.run(function()

T.test('sound: synthesize every effect as WAV', function()
  for name in pairs(sound.effects) do
    local p = sound.path(name)
    local f = assert(io.open(p, 'rb'))
    local data = f:read('*a')
    f:close()
    T.eq(data:sub(1, 4), 'RIFF', name .. ' header')
    assert(#data > 2000, name .. ' too short')
  end
  T.note('%d effects in %s', vim.tbl_count(sound.effects), vim.fn.fnamemodify(sound.path('blip'), ':h'))
end)

-- Plays `name` at volume 0 and waits: exit code, ms.
local function play_out(name)
  local code, ms
  assert(sound.play(name, { force = true, volume = 0, on_exit = function(c, m) code, ms = c, m end }), 'spawn failed')
  T.wait(8000, function() return code ~= nil end, name .. ' finished')
  return code, ms
end
-- Runs fn with another program as the player and a clean slate, then puts things back.
local function with_player(bin, fn)
  local real = sound.player_bin
  local function reset()
    local pid = sound.player_pid()
    if pid then uv.kill(pid, 'sigterm'); T.wait(2000, function() return sound.player_pid() ~= pid end, 'player gone') end
    sound.crashes = 0
  end
  reset()
  if bin then sound.player_bin = function() return bin end end
  local ok, err = pcall(fn)
  sound.player_bin = real
  reset()
  assert(ok, err)
end
-- Machines without any audio output (CI) can't finish a sound either way.
local audio
local function no_audio()
  if audio == nil then audio = vim.system({ 'afplay', '-v', '0', sound.path('blip') }):wait(5000).code == 0 end
  if not audio then T.note('no audio output here: skipped') end
  return not audio
end

T.test('sound: one player plays effects without blocking the editor, and stays for the next', function()
  if no_audio() then return end
  with_player(nil, function()
    local t0 = uv.hrtime()
    assert(sound.play('blip', { force = true, volume = 0 }), 'spawn failed')
    local returned = (uv.hrtime() - t0) / 1e6
    local pid = assert(sound.player_pid(), 'the player runs')
    local code, ms = play_out('tick1')
    T.eq(code, 0, 'exit code')
    code, ms = play_out('tick2') -- the speakers are open by now
    T.eq(code, 0, 'exit code')
    T.eq(sound.player_pid(), pid, 'the same process')
    T.note('play() returned in %.1fms; a 45ms tick took %.0fms', returned, ms)
    assert(returned < 20, 'play() blocked')
    assert(ms >= 40 and ms < 400, 'took ' .. ms)
    T.eq(sound.crashes, 0, 'no crash')
  end)
end)

T.test('sound: without the player, or when it dies, hangs or keeps crashing, afplay takes over', function()
  if no_audio() then return end
  with_player('/no/such/player', function()
    T.eq(play_out('blip'), 0, 'no player: exit code')
    T.eq(sound.player_pid(), nil, 'nothing started')
  end)
  with_player(nil, function()
    play_out('tick1')
    local pid, code = sound.player_pid(), nil
    sound.play('coin', { force = true, volume = 0, on_exit = function(c) code = c end })
    uv.kill(pid, 'sigkill')
    T.wait(5000, function() return code ~= nil end, 'the sound it was playing')
    T.eq(code, 0, 'played anyway')
    T.eq(play_out('blip'), 0, 'the next one')
    assert(sound.player_pid() and sound.player_pid() ~= pid, 'a new player')
  end)
  with_player(nil, function() -- every sound reports back exactly once (the limits count on it)
    local names, ended = { 'coin', 'win', 'tick1', 'tick2', 'zap', 'combo' }, {}
    play_out('blip')
    for i, name in ipairs(names) do
      ended[i] = 0
      assert(sound.play(name, { force = true, volume = 0, on_exit = function() ended[i] = ended[i] + 1 end }), name)
    end
    T.eq(sound.play('blip', { force = true, volume = 0 }), nil, 'all voices taken')
    uv.kill(sound.player_pid(), 'sigkill')
    T.wait(8000, function() return not vim.tbl_contains(ended, 0) end, 'all ended')
    T.sleep(200)
    T.eq(table.concat(ended, ' '), '1 1 1 1 1 1', 'times each one ended')
    T.eq(play_out('blip'), 0, 'voices free again')
  end)
  with_player('/usr/bin/false', function()
    for _ = 1, sound.MAX_CRASHES + 2 do T.eq(play_out('tick1'), 0, 'crashing player: exit code') end
    T.eq(sound.crashes, sound.MAX_CRASHES, 'gave up on it')
  end)
  with_player('/bin/cat', function() -- takes commands, never answers one
    local stuck = sound.STUCK_MS
    sound.STUCK_MS = 300
    local ok, err = pcall(function()
      play_out('tick1')
      T.eq(sound.player_pid(), nil, 'the hung player was ended')
    end)
    sound.STUCK_MS = stuck
    assert(ok, err)
  end)
end)

T.test('sound: the player ends with the app, even after kill -9', function()
  if not uv.fs_stat(sound.player_bin()) then return T.note('no player built here: skipped') end
  local out = vim.fn.tempname()
  local app = vim.system({ vim.v.progpath, '--clean', '--headless', '-c', string.format(
    [[lua local i, o = vim.uv.new_pipe(), vim.uv.new_pipe(); local _, pid = vim.uv.spawn(%q, { stdio = { i, o } }, function() end); local f = io.open(%q, 'w'); f:write(pid); f:close()]],
    sound.player_bin(), out) })
  local pid
  T.wait(5000, function()
    local f = io.open(out, 'r')
    if f then pid = tonumber(f:read('*a')); f:close() end
    return pid
  end, 'player started')
  local function alive() return uv.kill(pid, 0) == 0 end
  assert(alive(), 'runs while the app does')
  app:kill('sigkill')
  T.wait(2000, function() return not alive() end, 'player gone')
  vim.fn.delete(out)
end)

T.test('sound: a burst of tool-call ticks leaves room for other sounds', function()
  if no_audio() then return end
  local n, out = 0, 0
  local function play(name)
    local h = sound.play(name, { force = true, volume = 0, on_exit = function() out = out + 1 end })
    if h then n = n + 1 end
    return h
  end
  for i = 1, 10 do play('tick' .. i) end
  T.eq(n, sound.max_ticks, 'ticks at once')
  assert(play('coin'), 'a coin still plays')
  T.wait(5000, function() return out == n end, 'all done')
  assert(play('tick1'), 'ticks come back')
  T.wait(5000, function() return out == n end, 'the last one done')
end)

T.test('sound: say speaks with the hardcoded voice (rendered to a file)', function()
  local out = tmp .. '/say.aiff'
  local code, ms
  sound.say('New high score, insect.', { out = out, on_exit = function(c, m) code, ms = c, m end })
  T.wait(8000, function() return code ~= nil end, 'say exit')
  T.eq(code, 0, 'say exit code')
  local st = uv.fs_stat(out)
  assert(st and st.size > 1000, 'no audio rendered')
  T.note('voice %s rendered %d bytes in %.0fms', sound.voice, st.size, ms)
end)

T.test('figlet: fonts render, honor their layout, and skip fonts missing characters', function()
  local figlet = require('up.figlet')
  local n = 0
  for _, list in pairs(figlet.SIZES) do
    for _, name in ipairs(list) do
      local l = figlet.render('ABC', name)
      assert(l and #l > 0, 'font did not render: ' .. name)
      n = n + 1
    end
  end
  T.eq(figlet.font('ansi_regular').fit, false, 'ansi_regular is full width')
  T.eq(figlet.font('slant').fit, true, 'slant fits letters together')
  assert(not figlet.covers('X8', 'delta_corps_priest_1'), 'delta has no digits')
  local lines, name = figlet.fit('COMBO X8', 'large', 200)
  assert(lines and name ~= 'delta_corps_priest_1', 'fit picks a font that draws every character')
  T.note('%d fonts; picked %s for COMBO X8', n, name)
  for _, l in ipairs(figlet.render('X8', 'ansi_shadow')) do T.out('       ' .. l) end
end)


T.test('sound: the wingman never cuts DAEMON off; his line waits, stale ones are dropped', function()
  local sound = require('up.sound')
  local order = {}
  local function line(name, prio, len)
    sound.say(string.rep('x', len), { priority = prio, on_exit = function() order[#order + 1] = name end })
  end
  line('daemon', 2, 30)   -- ~1.6s of (muted, timed) speech
  T.sleep(200)
  line('wingman', 1, 8)   -- must wait, not interrupt
  T.wait(5000, function() return #order == 2 end, 'both spoke')
  T.eq(table.concat(order, ','), 'daemon,wingman', 'DAEMON finished first, then the wingman')
  -- DAEMON still interrupts DAEMON, and a line that waited too long is dropped
  order = {}
  local wait = sound.WAIT_MS
  sound.WAIT_MS = 100
  line('daemon-long', 2, 20)
  line('wingman-stale', 1, 8)
  T.wait(4000, function() return #order >= 1 end, 'daemon done')
  T.sleep(800)
  sound.WAIT_MS = wait
  T.eq(table.concat(order, ','), 'daemon-long', 'the stale wingman line was dropped')
end)

T.test('banner: ten styles, placed around the stage, two at a time, the rest queued', function()
  local banner = require('up.banner')
  banner.clear()
  local A = banner.area()
  local seen = {}
  for _, style in ipairs(banner.STYLES) do
    local b = banner.show('COMBO ×8', { style = style, sub = 'RAMPAGE', ms = 600, now = true })
    assert(b, style .. ' did not show')
    T.wait(800, function() return b.frames >= 4 end, style .. ' frames')
    assert(b.rect.col >= A.col and b.rect.col + b.rect.w <= A.col + A.w + 2, style .. ' stays on the stage')
    local text = drawn(b.buf)
    assert(text:find('%S'), style .. ' drew nothing')
    if style ~= 'assemble' and style ~= 'ticker' then assert(text:find('RAMPAGE'), style .. ' lost its subtitle') end
    seen[#seen + 1] = string.format('%s@%d,%d', style, b.rect.row, b.rect.col)
    T.wait(2500, function() return b.closed end, style .. ' closes')
  end
  T.note('%s', table.concat(seen, ' '))
  -- concurrency: at most MAX_ACTIVE at once, never overlapping; the rest wait
  local hs = {}
  for k = 1, 4 do hs[k] = banner.show('WAVE ' .. k, { ms = 700, style = 'stamp' }) end
  T.eq(#banner.active(), banner.MAX_ACTIVE, 'two on screen')
  T.eq(banner.queued(), 2, 'two waiting')
  local a, b = banner.active()[1].rect, banner.active()[2].rect
  assert(not (a.row < b.row + b.h and b.row < a.row + a.h and a.col < b.col + b.w and b.col < a.col + a.w), 'no overlap')
  T.wait(4000, function() return #banner.active() == 0 and banner.queued() == 0 end, 'queue drains')
  -- the sidebar is off limits
  require('up.sessions').open_sidebar()
  local r = banner.show('SIDE', { style = 'stamp', now = true, ms = 300 }).rect
  assert(r.col >= require('up.sidebar').width, 'banner over the sidebar')
  banner.clear()
end)

T.test('slots: the machine shows up somewhere different each time, off the sidebar', function()
  local slots, banner = require('up.slots'), require('up.banner')
  local A = banner.area()
  local spots = {}
  for _ = 1, 6 do
    local row, col = slots.spot()
    assert(col >= A.col and row >= A.row, 'on the stage')
    spots[row .. ',' .. col] = true
  end
  assert(vim.tbl_count(spots) >= 4, 'not random enough: ' .. vim.tbl_count(spots))
  local st = slots.pull({ outcome = 'loss', speed = 0.1 })
  local cfg = api.nvim_win_get_config(st.win)
  assert(cfg.col >= A.col, 'machine over the sidebar')
  st.close()
end)

T.test('flash: UI colors pulse, then restore exactly', function()
  local flash = require('up.flash')
  local before = api.nvim_get_hl(0, { name = 'StatusLine', link = false })
  flash.pulse({ duration = 400, ms = 30 })
  local seen = {}
  T.wait(300, function()
    local hl = api.nvim_get_hl(0, { name = 'StatusLine', link = false })
    if hl.bg then seen[hl.bg] = true end
    return vim.tbl_count(seen) >= 4
  end, 'color changes')
  T.wait(1000, function() return not flash.pulsing() end, 'pulse end')
  assert(vim.deep_equal(api.nvim_get_hl(0, { name = 'StatusLine', link = false }), before), 'StatusLine not restored')
  T.note('%d distinct StatusLine colors in 300ms', vim.tbl_count(seen))
end)

T.test('flash: see-through full-screen tint overlay', function()
  local t = require('up.flash').tint('#ff0055', 150, 60)
  local cfg = api.nvim_win_get_config(t.win)
  T.eq(cfg.width, vim.o.columns, 'tint width')
  T.eq(vim.wo[t.win].winblend, 60, 'winblend')
  T.wait(1000, function() return not api.nvim_win_is_valid(t.win) end, 'tint close')
end)

T.test("program window: a1k0n's original donut.c runs in a floating terminal", function()
  local p = require('up.programs').donut()
  assert(p.job > 0, 'jobstart failed')
  local function grab() return table.concat(T.lines(p.buf), '\n') end
  T.wait(4000, function() return grab():find('[@$#]') ~= nil end, 'donut pixels')
  T.sleep(1000)
  local a = grab()
  T.sleep(150)
  local b = grab()
  assert(a ~= b, 'donut is not animating')
  local rows = 0
  for _, l in ipairs(T.lines(p.buf)) do if l:find('%S') then rows = rows + 1 end end
  T.note('%d non-empty rows', rows)
  assert(rows >= 12, 'donut frame incomplete')
  for i, l in ipairs(T.lines(p.buf)) do if i % 2 == 0 then T.out('       ' .. l) end end
  p.close()
end)

T.test('3D models: 3d-ascii-viewer renders a model as donut-style ASCII', function()
  local model3d = require('up.model3d')
  local lines
  local t0 = uv.hrtime()
  model3d.snap(model3d.models() .. '/face_t0.obj', { w = 50, h = 24, az = 10, alt = 4, zoom = 95 }, function(l) lines = l end)
  T.wait(3000, function() return lines end, 'snap')
  T.note('one frame in %.1fms', (uv.hrtime() - t0) / 1e6)
  local text = table.concat(lines, '\n')
  assert(not text:find('[\27\r]'), 'escape codes or CR left in output')
  local ink = select(2, text:gsub('[%.,%-~:;=!%*#%$@]', ''))
  assert(ink > 400, 'too little drawn: ' .. ink)
  T.note('%d shaded cells', ink)
end)

T.test('DAEMON: face from the dark; eyes and open mouth glow from inside', function()
  local head = require('up.head')
  local done = false
  local seen = { eyes = 0, mouth = 0 }
  local s = head.speak('Look at you, hacker. A pathetic creature of meat and bone.', {
    out = tmp .. '/head.aiff', on_done = function() done = true end,
  })
  T.wait(10000, function()
    local rows = {}
    for _, h in ipairs((require('up.paint').get(s.buf))) do
      if h[4]:find('UpGlow[345]') then rows[h[1]] = true end
    end
    local n = vim.tbl_count(rows)
    if n >= 1 then seen.eyes = seen.eyes + 1 end
    if n >= 2 then seen.mouth = seen.mouth + 1 end -- eyes row(s) + mouth row(s)
    return done
  end, 'speech end')
  T.sleep(300)
  assert(seen.eyes > 0, 'eyes never glowed')
  assert(seen.mouth > 0, 'mouth never glowed')
  assert(vim.tbl_count(s.talk) >= 2, 'jaw never moved: ' .. vim.inspect(s.talk))
  assert(table.concat(T.lines(s.buf), '\n'):find('hacker'), 'caption missing')
  T.note('%d frames; glowing eyes in %d polls, eyes+mouth in %d; jaw %s', s.frames, seen.eyes, seen.mouth, vim.inspect(s.talk):gsub('%s+', ' '))
  T.wait(4000, function() return not head.is_open() end, 'head close')
end)

T.test('wingman: ship barrel-rolls across the screen, comm line shows', function()
  local done, r = false, nil
  r = require('up.wingman').roll({ quiet = true, ms = 1200, on_done = function() done = true end })
  local cols, frames = {}, {}
  T.wait(3000, function()
    if vim.api.nvim_win_is_valid(r.view.win) then
      cols[vim.api.nvim_win_get_config(r.view.win).col] = true
      frames[table.concat(T.lines(r.view.buf), '\n')] = true
    end
    return done
  end, 'roll end')
  assert(vim.tbl_count(cols) > 5, 'ship did not move')
  assert(vim.tbl_count(frames) > 5, 'ship did not roll')
  T.note('%d positions, %d distinct frames', vim.tbl_count(cols), vim.tbl_count(frames))
end)

T.test('psychic: a levitating brain reads your mind, moves your sessions, fakes a quit, sees your next prompt', function()
  local psychic, game, events, sessions = require('up.psychic'), require('up.game'), require('up.events'), require('up.sessions')
  fresh()
  -- its own throwaway level, achievements and scoreboard: no surprise level-ups
  -- mid-test, and the combo its prompts build ends here, not in a later test
  require('up.xp').sandbox(true)
  require('up.achievements').sandbox(true)
  require('up.combo').sandbox(true)
  -- another project's transcript on this machine: the psychic must never bring it up
  local dir = vim.fn.tempname()
  local old_env = vim.env.CLAUDE_CONFIG_DIR
  vim.env.CLAUDE_CONFIG_DIR = dir
  vim.fn.mkdir(dir .. '/projects/-x-tax-scraper', 'p')
  local tf = assert(io.open(dir .. '/projects/-x-tax-scraper/11111111-2222-3333-4444-555555555555.jsonl', 'w'))
  tf:write(vim.json.encode({ type = 'user', cwd = '/x/tax-scraper', message = { role = 'user', content = 'secret plans' } }) .. '\n')
  tf:close()

  -- what it watches you do (in memory only), turned into meta commentary
  psychic.reset()
  local function emit(kind, d) events.emit({ src = 'up', kind = kind, d = d }) end
  local function prompt(text)
    local p = { hook_event_name = 'UserPromptSubmit', session_id = 'psy', prompt = text }
    events.emit({ src = 'hook', sid = 'psy', kind = 'UserPromptSubmit', d = events.slim_hook(p), raw = p })
  end
  for _ = 1, 16 do emit('up.switch', { n = 1 }) end
  emit('up.esc_spam', { n = 6 })
  emit('up.backspace', { n = 20 })
  emit('up.backspace', { n = 20 })
  emit('up.away', { ms = 600000, done = 0 })
  emit('up.away', { ms = 300000, done = 1 })
  emit('up.typing', { wpm = 47, chars = 80 })
  for _, t in ipairs({ 'fix it', 'continue', 'please make it faster', 'WHY IS THIS STILL BROKEN', 'fix the tests?' }) do prompt(t) end
  local said = table.concat(psychic.behavior(), '\n')
  for _, want in ipairs({ 'switched sessions 16 times', 'mashed Escape 6 times', 'backspace 2 times', 'walked away 2 times. 15 minutes',
    "'fix it'. 'continue'. 'fix the tests?'.", 'shouted at your agents once', '47 words per minute',
    'average 3 words' }) do
    assert(said:find(want, 1, true), 'missing "' .. want .. '" in:\n' .. said)
  end
  T.eq(psychic.top_word(), 'fix', 'most common first word, from this run')
  local everything = said .. '\n' .. table.concat(psychic.facts(), '\n')
  assert(not everything:find('tax') and not everything:find('secret'), 'read outside the app: ' .. everything)

  -- the stage: brain in brain colors, ripples around it, captions, it bobs
  local done = false
  local s = psychic.read({ n = 2, out = tmp .. '/psy', on_done = function() done = true end })
  -- the wingman radios in mid-sentence (a promotion): it flies by in silence
  T.sleep(150)
  local wing = require('up.wingman').roll({ ms = 800 })
  local seen, tops = { brain = 0, ripple = 0, spark = 0 }, {}
  T.wait(30000, function()
    local top
    for _, h in ipairs((require('up.paint').get(s.buf))) do
      if h[4]:find('UpPsyBrain') then seen.brain = seen.brain + 1; top = math.min(top or 999, h[1]) end
      if h[4]:find('UpPsyRipple') then seen.ripple = seen.ripple + 1 end
      if h[4] == 'UpPsySpark' then seen.spark = seen.spark + 1 end
    end
    if top then tops[top] = true end
    return done
  end, 'reading end')
  vim.env.CLAUDE_CONFIG_DIR = old_env
  assert(seen.brain > 0, 'no brain')
  assert(seen.ripple > 0, 'no ripples')
  assert(vim.tbl_count(tops) >= 2, 'brain never bobbed')
  T.eq(#s.said, 4, 'opener, two observations, closer')
  for k = 2, 3 do assert(said:find(s.said[k], 1, true), 'not about your behavior: ' .. s.said[k]) end
  for k = 1, 4 do assert(vim.uv.fs_stat(tmp .. '/psy' .. k .. '.aiff'), 'line ' .. k .. ' was cut off: ' .. vim.inspect(vim.fn.readdir(tmp))) end
  assert(wing.view, 'the wingman still flew by')
  T.note('%d frames; said: %s', s.frames, table.concat(s.said, ' | '))
  T.wait(4000, function() return not psychic.is_open() end, 'stage close')

  -- hands off: keep still and the sessions switch by themselves, then come home
  local a = require('up.demo').fake({ name = 'psy-a' })
  local b = require('up.demo').fake({ name = 'psy-b' })
  local home = sessions.cur
  local visited, hs = {}, nil
  done = false
  hs = psychic.hands({ wait = 600, on_done = function() done = true end })
  T.wait(30000, function() visited[sessions.cur] = true; return done end, 'hands end')
  T.eq(hs.touched, false, 'kept still')
  T.eq(vim.tbl_count(visited), 2, 'sessions moved')
  T.eq(sessions.cur, home, 'back where you were')
  T.wait(4000, function() return not psychic.is_open() end, 'stage close')
  -- touch a key and it knows; the key still goes through
  done = false
  hs = psychic.hands({ wait = 5000, on_done = function() done = true end })
  T.wait(10000, function() return hs.caption[1] == '...' end, 'waiting for hands off')
  vim.api.nvim_input('<Esc>')
  T.wait(30000, function() return done end, 'hands end')
  T.eq(hs.touched, true, 'felt the key')
  T.wait(4000, function() return not psychic.is_open() end, 'stage close')

  -- the fake quit: the whole screen is your shell prompt, then it comes back
  done = false
  local bo = psychic.blackout({ ms = 800, on_done = function() done = true end })
  local cfg = vim.api.nvim_win_get_config(bo.win)
  T.eq(cfg.width, vim.o.columns, 'covers the screen')
  local text = table.concat(T.lines(bo.buf), '\n')
  assert(text:find(bo.prompt .. 'ultraprompt', 1, true), text)
  assert(bo.prompt:find((vim.env.USER or 'user') .. '@', 1, true), bo.prompt)
  T.wait(30000, function() return done end, 'the psychic comes back')
  assert(not vim.api.nvim_win_is_valid(bo.win), 'shell gone')
  T.wait(4000, function() return not psychic.is_open() end, 'stage close')

  -- prophecy: the next prompt fulfils it (PROPHECY FULFILLED) or not
  local before = vim.deepcopy(game.fired)
  done = false
  psychic.prophecy({ word = 'fix', out = tmp .. '/psy-p', on_done = function() done = true end })
  T.wait(30000, function() return done end, 'prophecy spoken')
  T.wait(4000, function() return not psychic.is_open() end, 'stage close')
  prompt('Fix the flaky test')
  T.wait(3000, function() return (game.fired.prophecy_fulfilled or 0) > (before.prophecy_fulfilled or 0) end, 'fulfilled')
  T.eq(psychic.pending, nil, 'used up')
  T.wait(30000, function() return not psychic.is_open() end, 'stage close')
  psychic.pending = { word = 'fix' }
  prompt('add a dark mode')
  T.wait(3000, function() return (game.fired.prophecy_failed or 0) > (before.prophecy_failed or 0) end, 'missed')
  T.wait(30000, function() return not psychic.is_open() end, 'stage close')
  assert(require('up.achievements').unlocked('prophet'), 'achievement')
  sessions.close(a, { force = true })
  sessions.close(b, { force = true })
  require('up.combo').finish()
  require('up.combo').sandbox(false)
  require('up.xp').sandbox(false)
  require('up.achievements').sandbox(false)
  fresh()
end)

T.test('characters: one whose line is cut off by another leaves, also when muted or still rendering', function()
  local head, galaxy = require('up.head'), require('up.galaxy')
  fresh()
  assert(sound.muted, 'this suite runs muted')
  head.speak(('a very long line '):rep(20))
  T.sleep(300)
  galaxy.speak({ 'Enough.' }) -- same rank: he takes the voice
  T.wait(5000, function() return not head.is_open() end, 'DAEMON leaves')
  T.wait(15000, function() return not galaxy.is_open() end, 'the Elder Spiral finishes')
  -- cut off while its voice is still being rendered: told once
  local orig_pre, orig_fx, orig_muted, ended = sound.prerender, sound.fx_available, sound.muted, 0
  sound.prerender, sound.fx_available, sound.muted = function() end, function() return true end, false
  sound.say('never rendered', { fx = 'cosmic', on_exit = function() ended = ended + 1 end })
  sound.stop_speech()
  sound.prerender, sound.fx_available, sound.muted = orig_pre, orig_fx, orig_muted
  T.wait(1000, function() return ended == 1 end, 'told')
  T.sleep(100)
  T.eq(ended, 1, 'once')
end)

T.test('galaxy: THE ELDER SPIRAL spins in, a golden core in blue arms, speaks its wisdom, collapses; milestones call it', function()
  local galaxy, game, events, stats = require('up.galaxy'), require('up.game'), require('up.events'), require('up.stats')
  fresh()
  local lines = { 'He who controls the prompts controls the universe.', 'All code returns to stardust. Commit anyway.' }
  local done, s = false, nil
  -- a release has no Python to render the effect with: it ships the lines as files
  local sound = require('up.sound')
  local renders = sound.fx_available()
  if not renders then
    for _, l in ipairs(galaxy.LINES) do
      assert(sound.bundled(l, vim.tbl_extend('force', galaxy.FX, { voice = galaxy.VOICE, rate = galaxy.RATE })), 'not shipped: ' .. l)
    end
  end
  s = galaxy.speak(lines, { out = renders and tmp .. '/gal' or nil, on_done = function() done = true end })
  local seen, frames, sizes = { core = 0, arm = 0, nebula = 0, spark = 0, field = 0 }, {}, {}
  local center_core = 0
  T.wait(40000, function()
    if vim.api.nvim_buf_is_valid(s.buf) then
      local lit = 0
      for _, h in ipairs((require('up.paint').get(s.buf))) do
        local g = h[4]
        for k in pairs(seen) do
          if g:find('UpGal' .. k) or (k == 'spark' and g == 'UpGalSpark') or (k == 'field' and g:find('UpGalField')) then seen[k] = seen[k] + 1 end
        end
        if g:find('UpGalcore') or g:find('UpGalarm') or g:find('UpGalnebula') then lit = lit + (h[3] - h[2]) end
      end
      sizes[#sizes + 1] = lit
      local l = T.lines(s.buf)
      frames[table.concat(l, '\n')] = true
    end
    return done
  end, 'the visit')
  for k, n in pairs(seen) do assert(n > 0, 'never drew ' .. k) end
  assert(vim.tbl_count(frames) > 20, 'the galaxy did not turn')
  -- it grows out of a point, and shrinks back into one
  local peak = 0
  for _, n in ipairs(sizes) do peak = math.max(peak, n) end
  assert(sizes[1] < peak / 4, string.format('spun in from a point: first %d, peak %d', sizes[1], peak))
  T.eq(#s.said, 2, 'both lines')
  -- the cosmic voice: rendered through the effect, longer than the plain line (slowed, a reverb tail)
  for k = 1, renders and 2 or 0 do
    local f = assert(io.open(tmp .. '/gal' .. k .. '.wav', 'rb'), 'line ' .. k .. ' spoken')
    local data = f:read('*a')
    f:close()
    T.eq(data:sub(1, 4), 'RIFF', 'line ' .. k .. ' is a WAV')
    local secs = (#data - 44) / 2 / 22050
    assert(secs > #lines[k] * 0.06 + 1.2, string.format('line %d: %.1fs, too short for the cosmic voice', k, secs))
  end
  -- cached: a line already rendered comes back at once
  local t0, got = vim.uv.now(), nil
  require('up.sound').prerender(lines[1], vim.tbl_extend('force', galaxy.FX, { voice = galaxy.VOICE, rate = galaxy.RATE }), function(p) got = p end)
  if renders then
    T.wait(1000, function() return got end, 'cached render')
    assert(vim.uv.now() - t0 < 200, 'not cached')
  end
  assert(not vim.api.nvim_win_is_valid(s.win), 'window left up')
  T.note('%d frames, %d distinct; lit cells from %d to %d', s.frames, vim.tbl_count(frames), sizes[1], peak)

  -- the next all-time prompt milestone calls it
  local spoke
  local orig = galaxy.speak
  galaxy.speak = function(l, o) spoke = l; return orig(l, o) end
  local miles = game.SAGE_MILESTONES
  game.SAGE_MILESTONES = { (stats.store.alltime.prompts or 0) + 1 }
  local p = { hook_event_name = 'UserPromptSubmit', session_id = 'gal', prompt = 'one more' }
  require('up.combo').sandbox(true)
  events.emit({ src = 'hook', sid = 'gal', kind = 'UserPromptSubmit', d = events.slim_hook(p), raw = p })
  T.wait(6000, function() return spoke ~= nil end, 'the milestone visit')
  galaxy.speak = orig
  game.SAGE_MILESTONES = miles
  assert(spoke[1]:find('prompts. Each one a photon'), spoke[1])
  T.wait(40000, function() return not galaxy.is_open() end, 'it leaves')
  require('up.combo').finish()
  require('up.combo').sandbox(false)
  fresh()
end)

local function post(path, body, token)
  local server = require('up.server')
  return T.sh(string.format([[curl -s -o /dev/null -w '%%{http_code}' -H "x-up-token: $TOK" --data-binary @- %s <<'JSON'
%s
JSON]], server.url(path), body), { TOK = token or server.token })
end


T.test('slots: every outcome lands as arranged (near miss, LDW, anticipation, credits)', function()
  local slots = require('up.slots')
  local b = slots.bank()
  -- earlier tests send prompts, and any prompt may pull the machine on its own
  -- (slots.maybe): let a pull still spinning finish, or ours is refused
  T.wait(15000, function() return not slots.is_open() end, 'an earlier pull to finish')
  for _, outcome in ipairs({ 'jackpot', 'triple', 'pair', 'near', 'loss' }) do
    local c0 = b.credits
    local st = slots.pull({ outcome = outcome, speed = 0.15 })
    assert(st, 'pull started')
    T.wait(1500, function() return st.lever and st.lever > 0 end, 'lever')
    local spun = {}
    T.wait(3000, function() spun[table.concat(slots.payline(st))] = true; return st.phase == 'result' end, outcome .. ' to settle')
    local line = slots.payline(st)
    local same12, same23 = line[1] == line[2], line[2] == line[3]
    if outcome == 'jackpot' then assert(same12 and same23 and line[1] == '7', 'jackpot ' .. table.concat(line, ' ')) end
    if outcome == 'triple' then assert(same12 and same23 and line[1] ~= '7', 'triple') end
    if outcome == 'pair' then assert(same12 and not same23, 'pair') end
    if outcome == 'near' then
      assert(line[1] == '7' and line[2] == '7' and line[3] ~= '7', 'near: two sevens on the line')
      T.eq(slots.STRIP[(st.pos[3]) % #slots.STRIP + 1], '7', 'near: the third seven one click below')
    end
    if outcome == 'loss' then assert(not same12 and not same23 and line[1] ~= line[3], 'loss') end
    T.eq(st.anticipation_possible, same12, 'third reel drags exactly when the first two match')
    T.eq(b.credits, c0 - slots.BET + slots.PAYOUT[outcome], outcome .. ' credits')
    assert(vim.tbl_count(spun) > 3, 'reels visibly spun')
    T.wait(3000, function() return not slots.is_open() end, 'machine closes')
  end
  assert(slots.PAYOUT.pair < slots.BET, 'a "win" that pays less than the bet (LDW)')
  -- random pulls: never more than PITY prompts without one (cooldown aside)
  slots.COOLDOWN, slots.CHANCE = 0, 0
  local pulled = 0
  for _ = 1, slots.PITY do
    local st = slots.maybe()
    if st then pulled = pulled + 1; st.close() end
  end
  T.eq(pulled, 1, 'pity pull')
  T.note('bank: %d credits, %d pulls, %d jackpots', b.credits, b.pulls, b.jackpots)
end)


T.test('floats: opening them again and again leaves nothing behind in Neovim', function()
  -- a namespace Neovim makes for a window is never freed and slows every redraw (anim.lua)
  local anim = require('up.anim')
  local buf = api.nvim_create_buf(false, true)
  -- over an agent's terminal, as in real use: floats inherit from the window in front
  fresh()
  require('up.sessions').new({ name = 'front', cmd = { 'sh', '-c', 'sleep 100' } })
  T.eq(vim.bo[api.nvim_win_get_buf(0)].buftype, 'terminal', 'a terminal is in front')
  local n = 0
  local function next_ns() n = n + 1; return api.nvim_create_namespace('leak-test-' .. n) end
  local function round()
    local win = anim.float(buf, false, { relative = 'editor', row = 1, col = 1, width = 10, height = 2 })
    anim.winhl(win, 'NormalFloat:UpBannerBg,FloatBorder:UpBanWhite')
    T.eq(vim.wo[win].number, false, 'bare window')
    T.eq(vim.wo[win].winhighlight, '', 'no per-window colors')
    local ns = api.nvim_get_hl_ns({ winid = win })
    T.eq(api.nvim_get_hl(ns, { name = 'NormalFloat' }).link, 'UpBannerBg', 'background')
    T.eq(api.nvim_get_hl(ns, { name = 'FloatBorder' }).link, 'UpBanWhite', 'border')
    anim.close_win(win)
  end
  round()
  local before = next_ns()
  for _ = 1, 50 do round() end
  T.eq(next_ns() - before, 1, 'namespaces made by 50 more floats (plus this check)')
  fresh()
  -- and nobody goes around the helper
  for _, path in ipairs(vim.fn.glob(require('up').root .. '/lua/up/**/*.lua', true, true)) do
    local code = table.concat(vim.fn.readfile(path), '\n'):gsub('%-%-[^\n]*', '')
    if not path:find('/anim.lua', 1, true) then
      assert(not code:find("style = 'minimal'", 1, true) and not code:find('%.winhighlight%s*='), path .. ': open floats with anim.float / anim.winhl')
    end
  end
end)

T.test('paint: only rows whose colors changed are drawn again', function()
  local paint, api = require('up.paint'), vim.api
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, { 'one', 'two', 'three', 'four' })
  local ranges, redraw = {}, api.nvim__redraw
  api.nvim__redraw = function(o) ranges[#ranges + 1] = o.range[1] .. '-' .. o.range[2]; return redraw(o) end
  local ok, err = pcall(function()
    local function set(hl2, virt) ranges = {}; paint.set(buf, { { 0, 0, 3, 'Title' }, { 1, 0, 3, hl2 }, { 1, 1, 2, 'Title' } }, virt); return table.concat(ranges, ' ') end
    T.eq(set('Comment'), '0-2', 'first time: every painted row')
    T.eq(set('Comment'), '', 'the same again: nothing')
    T.eq(set('Error'), '1-2', 'one color')
    T.eq(set('Error', { { 3, 2, '*', 'Title' } }), '3-4', 'an overlay appears')
    T.eq(set('Error', { { 3, 3, '*', 'Title' } }), '3-4', 'and moves')
    T.eq(set('Error'), '3-4', 'and goes')
    ranges = {}; paint.clear(buf)
    T.eq(table.concat(ranges, ' '), '0-2', 'cleared')
  end)
  api.nvim__redraw = redraw
  api.nvim_buf_delete(buf, { force = true })
  assert(ok, err)
end)

T.test('juice: popups rise and fade, coins and confetti fall on a see-through layer, floats shake', function()
  local juice = require('up.juice')
  local win = juice.popup('+42', { row = 20, col = 30 })
  local r0 = api.nvim_win_get_config(win).row
  T.sleep(500)
  assert(api.nvim_win_get_config(win).row < r0, 'popup rises')
  T.wait(1500, function() return not api.nvim_win_is_valid(win) end, 'popup closes')
  juice.coins({ n = 20, life = 0.8 })
  juice.burst({ n = 20, life = 0.8 })
  T.sleep(200)
  local layer = juice.layer_win()
  assert(layer and api.nvim_win_is_valid(layer), 'particle layer up')
  T.eq(api.nvim_win_get_config(layer).zindex, 1, 'below every other float (it would hide them)')
  T.eq(vim.wo[layer].winblend, 100, 'see-through')
  local txt = drawn(api.nvim_win_get_buf(layer))
  assert(txt:find('[%$▪◆✦%*•¢●]'), 'particles drawn')
  T.wait(3000, function() return juice.active() == 0 and not api.nvim_win_is_valid(layer) end, 'particles done, layer closed')
  local f = api.nvim_open_win(api.nvim_create_buf(false, true), false, { relative = 'editor', row = 5, col = 10, width = 5, height = 1, zindex = 180 })
  juice.shake(200)
  T.sleep(80)
  T.wait(1000, function() local c = api.nvim_win_get_config(f); return c.row == 5 and c.col == 10 end, 'shake restores position')
  api.nvim_win_close(f, true)
end)

T.test('combo: prompts chain, tool calls score x combo, the meter drains, high score saved', function()
  local combo, events = require('up.combo'), require('up.events')
  local seen = {}
  local function spy(e) seen[#seen + 1] = e.kind .. ':' .. (e.d.n or '') end
  for _, k in ipairs({ 'up.combo', 'up.combo_hit', 'up.combo_end' }) do events.on(k, spy) end
  local timeout = combo.TIMEOUT
  combo.TIMEOUT = 600
  local function hook(kind, p) p = p or {}; p.hook_event_name = kind; p.session_id = 'combo-1'; events.emit({ src = 'hook', sid = 'combo-1', kind = kind, d = events.slim_hook(p), raw = p }) end
  -- a combo left running by an earlier test would end on our first prompt and
  -- set its own high score: start from an empty meter
  combo.state = { n = 0, hits = 0, score = 0, last = 0, started = 0 }
  local best0 = combo.records().best_score
  hook('UserPromptSubmit', { prompt = 'one' })
  hook('UserPromptSubmit', { prompt = 'two' })
  hook('UserPromptSubmit', { prompt = 'three' })
  T.eq(combo.state.n, 3, 'combo x3')
  hook('PreToolUse', { tool_name = 'Edit', tool_use_id = 'c1', tool_input = { file_path = '/x/a.lua' } })
  hook('PostToolUse', { tool_name = 'Edit', tool_use_id = 'c1', tool_input = { file_path = '/x/a.lua' }, tool_response = { structuredPatch = { { lines = { '+a', '+b', '-c' } } } } })
  hook('PostToolUseFailure', { tool_name = 'Bash', tool_use_id = 'c2', tool_input = { command = 'make' }, error = 'Exit code 1' })
  -- 100+200+300 for prompts, (10+3)*3 for the edit, 5*3 "for trying"
  T.eq(combo.state.score, 600 + 39 + 15, 'score')
  assert(combo.left() > 0.5, 'meter full right after a prompt')
  T.wait(2000, function() return not combo.active() and combo.state.n == 0 end, 'combo ends when the meter runs out')
  combo.TIMEOUT = timeout
  for _, k in ipairs({ 'up.combo', 'up.combo_hit', 'up.combo_end' }) do events.off(k, spy) end
  local text = table.concat(seen, ' ')
  assert(text:find('up.combo:3') and text:find('up.combo_hit') and text:find('up.combo_end:3'), text)
  if 654 > best0 then T.eq(combo.records().best_score, 654, 'high score recorded') end
end)

T.test('game: DAEMON waits for the wingman instead of losing his turn (fast switching, level up with a promotion)', function()
  local events, head, wingman, game = require('up.events'), require('up.head'), require('up.wingman'), require('up.game')
  head.close()
  T.wait(5000, function() return wingman.flying == 0 and game.stage_free() end, 'stage free to start')
  -- held Alt-j: rung 20 (the wingman) and rung 35 (DAEMON) a moment apart
  events.emit({ src = 'up', kind = 'up.switch_frenzy', d = { n = 20, step = 3 } })
  events.emit({ src = 'up', kind = 'up.switch_frenzy', d = { n = 35, step = 4 } })
  T.wait(1000, function() return wingman.flying > 0 end, 'wingman in the air')
  assert(not head.is_open(), 'DAEMON waits while the wingman flies')
  T.wait(4000, function() return head.is_open() end, 'DAEMON takes the stage after the pass')
  head.close()
  T.wait(5000, function() return wingman.flying == 0 and game.stage_free() end, 'stage free again')
  -- level 5 with a promotion: PROMOTED launches the wingman, DAEMON follows
  require('up.xp').sandbox(true)
  events.emit({ src = 'up', kind = 'up.level', d = { level = 5, title = 'Test Title', new_title = 'Test Title' } })
  T.wait(1000, function() return wingman.flying > 0 end, 'promotion wingman in the air')
  T.wait(4000, function() return head.is_open() end, 'level-5 DAEMON still speaks')
  head.close()
  require('up.xp').sandbox(false)
end)

T.test('game: DAEMON blesses dangerous commands and gloats over failures, rarely (cooldowns)', function()
  local events, head, game = require('up.events'), require('up.head'), require('up.game')
  head.close()
  T.wait(5000, function() return game.stage_free() end, 'stage free to start')
  local said = {}
  local orig = head.speak
  head.speak = function(text, o) said[#said + 1] = text; return orig(text, o) end
  local gap, kind_gap = game.DAEMON_GAP, game.DAEMON_KIND_GAP
  game.DAEMON_GAP, game.DAEMON_KIND_GAP = 0, 0
  local function tool(d) events.emit({ src = 'up', sid = 'daemon-1', kind = 'up.tool', d = vim.tbl_extend('force', { name = 'Bash', ok = true }, d) }) end
  -- a dangerous command that ran: he blesses it, naming it when the line has room
  tool({ summary = 'rm -rf build dist' })
  T.wait(4000, function() return #said == 1 end, 'DAEMON on rm -rf')
  assert(head.is_open(), 'he is on stage')
  local danger_line = said[1]
  local known = false
  for _, l in ipairs(game.DAEMON_LINES.danger) do
    if danger_line == l or danger_line == string.format(l, 'rm -rf build dist') then known = true end
  end
  assert(known, 'a danger line: ' .. danger_line)
  head.close()
  -- a dangerous command that failed: no blessing
  T.wait(5000, function() return game.stage_free() end, 'stage free')
  tool({ summary = 'sudo rm -rf /', ok = false })
  T.sleep(600)
  T.eq(#said, 1, 'a failed dangerous command does not bring him')
  -- cooldowns: back to the real ones, and the next failure finds him resting
  game.DAEMON_GAP, game.DAEMON_KIND_GAP = gap, kind_gap
  tool({ summary = 'git push --force' })
  events.emit({ src = 'up', sid = 'daemon-1', kind = 'up.interrupt', d = {} })
  T.sleep(800)
  T.eq(#said, 1, 'at most one entrance every ' .. (gap / 60000) .. ' minutes')
  head.speak = orig
  head.close()
end)

T.test('game: the Elder Spiral answers impatience and shouting (not the psychic)', function()
  local events, game, galaxy, psychic = require('up.events'), require('up.game'), require('up.galaxy'), require('up.psychic')
  T.wait(5000, function() return game.stage_free() end, 'stage free to start')
  local said, psy = {}, 0
  local orig_speak, orig_hands, orig_black = galaxy.speak, psychic.hands, psychic.blackout
  galaxy.speak = function(lines) said[#said + 1] = lines[1] end
  psychic.hands = function() psy = psy + 1 end
  psychic.blackout = function() psy = psy + 1 end
  local hc, bc = game.HANDS_CHANCE, game.BLACKOUT_CHANCE
  game.HANDS_CHANCE, game.BLACKOUT_CHANCE = 1, 1
  -- restore the stubs even when a check fails: later tests (the demo) need the real gags
  local ok, err = pcall(function()
    -- the psychic test shouts too ('WHY IS THIS STILL BROKEN'): its turn used the cooldowns
    game.reset_cooldown('spiral_watch', 'spiral_shout')
    events.emit({ src = 'up', sid = 'spiral-1', kind = 'up.watched_pot', d = { n = 3 } })
    T.wait(1000, function() return #said == 1 end, 'the Spiral on a watched pot')
    assert(vim.tbl_contains(galaxy.WATCH_LINES, said[1]), said[1])
    local p = { hook_event_name = 'UserPromptSubmit', session_id = 'spiral-1', prompt = 'WHY IS THIS STILL BROKEN' }
    events.emit({ src = 'hook', sid = 'spiral-1', kind = 'UserPromptSubmit', d = events.slim_hook(p), raw = p })
    T.wait(7000, function() return #said == 2 end, 'the Spiral after shouting (after the wingman, if a level-up sent him)')
    assert(vim.tbl_contains(galaxy.SHOUT_LINES, said[2]), said[2])
    T.eq(psy, 0, 'the psychic stays out of both')
  end)
  game.HANDS_CHANCE, game.BLACKOUT_CHANCE = hc, bc
  galaxy.speak, psychic.hands, psychic.blackout = orig_speak, orig_hands, orig_black
  assert(ok, err)
end)

T.test('game: slacking (nothing running, nothing sent) gets a toast, then DAEMON, then the Elder Spiral', function()
  local game, head, galaxy, sessions, stats = require('up.game'), require('up.head'), require('up.galaxy'), require('up.sessions'), require('up.stats')
  fresh()
  T.wait(5000, function() return game.stage_free() end, 'stage free to start')
  local said = {}
  local orig_head, orig_gal = head.speak, galaxy.speak
  head.speak = function(t) said[#said + 1] = 'daemon: ' .. t end
  galaxy.speak = function(l) said[#said + 1] = 'spiral: ' .. l[1] end
  local gap = game.DAEMON_GAP
  game.DAEMON_GAP = 0
  local s = sessions.new({ name = 'lonely', cmd = { 'sh', '-c', 'exec cat' } })
  game.slack_reset()
  local t0 = vim.uv.now()
  T.eq(game.slack_tick(t0 + 60000), nil, 'a minute is nothing')
  T.eq(game.slack_tick(t0 + game.SLACK_MS[1]), 1, 'toast at 3 min')
  T.eq(game.slack_tick(t0 + game.SLACK_MS[1] + 1000), nil, 'once per step')
  T.eq(game.slack_tick(t0 + game.SLACK_MS[2]), 2, 'DAEMON at 6 min')
  T.wait(1000, function() return #said == 1 end, 'DAEMON spoke')
  T.eq(said[1], 'daemon: Only 1 agent? I expected an army, insect.', 'counts your agents')
  T.eq(game.slack_tick(t0 + game.SLACK_MS[3]), 3, 'the Spiral at 12 min')
  T.wait(1000, function() return #said == 2 end, 'the Spiral spoke')
  assert(vim.tbl_contains(galaxy.IDLE_LINES, said[2]:sub(9)), said[2])
  T.eq(game.slack_tick(t0 + 60 * 60000), nil, 'then quiet')
  -- an agent at work ends the stretch: it starts over from the toast
  stats.set_state(stats.session(s.id), 'busy')
  T.eq(game.slack_tick(), nil, 'working is not slacking')
  stats.set_state(stats.session(s.id), 'done')
  T.eq(game.slack_tick(vim.uv.now() + game.SLACK_MS[1]), 1, 'a new stretch starts with the toast')
  -- a prompt resets it too
  game.slack_reset()
  T.eq(game.slack_tick(vim.uv.now() + 60000), nil, 'reset by a prompt')
  game.DAEMON_GAP = gap
  head.speak, galaxy.speak = orig_head, orig_gal
  fresh()
end)

T.test('game: notable events fire their effects (EVENTS.md tiers)', function()
  local game, events, sessions = require('up.game'), require('up.events'), require('up.sessions')
  local before = vim.deepcopy(game.fired)
  local function hook(sid, kind, p) p = p or {}; p.hook_event_name = kind; p.session_id = sid; events.emit({ src = 'hook', sid = sid, kind = kind, d = events.slim_hook(p), raw = p }) end
  local function patch(a, r)
    local l = {}
    for _ = 1, a do l[#l + 1] = '+x' end
    for _ = 1, r do l[#l + 1] = '-y' end
    return { structuredPatch = { { lines = l } } }
  end
  local id = 0
  local function tool(sid, name, input, ok, resp)
    id = id + 1
    hook(sid, 'PreToolUse', { tool_name = name, tool_use_id = 'g' .. id, tool_input = input })
    hook(sid, ok and 'PostToolUse' or 'PostToolUseFailure', { tool_name = name, tool_use_id = 'g' .. id, tool_input = input, tool_response = resp, error = not ok and 'Exit code 1' or nil })
  end
  local A, B = 'game-a', 'game-b'
  hook(A, 'UserPromptSubmit', { prompt = 'WHY IS THIS BROKEN AGAIN' })
  hook(B, 'UserPromptSubmit', { prompt = 'continue' })
  hook(A, 'UserPromptSubmit', { prompt = 'please fix the tests' })
  tool(A, 'Edit', { file_path = '/a/x.ts' }, true, patch(60, 5))
  tool(A, 'Edit', { file_path = '/a/y.ts' }, true, patch(250, 10))
  tool(A, 'Bash', { command = 'npm test' }, false)
  tool(A, 'Bash', { command = 'npm test' }, false)
  tool(A, 'Bash', { command = 'npm test' }, false)
  tool(A, 'Bash', { command = 'npm test' }, true)
  tool(A, 'Bash', { command = 'git commit -m "x"' }, true)
  tool(A, 'Bash', { command = 'rm -rf build' }, true)
  hook(A, 'PermissionRequest', { tool_name = 'Bash', tool_input = { command = 'terraform apply' } })
  events.emit({ src = 'status', sid = A, kind = 'StatusLine', d = { session_id = A, context_window = { used_percentage = 92 } } })
  hook(A, 'Stop', {})
  hook(B, 'Stop', {})
  T.sleep(300)
  local new = {}
  for k, v in pairs(game.fired) do if v > (before[k] or 0) then new[#new + 1] = k end end
  table.sort(new)
  T.note('fired: %s', table.concat(new, ', '))
  for _, want in ipairs({ 'rage_prompt', 'lazy_prompt', 'polite', 'combo_3', 'big_edit', 'huge_edit', 'tilt', 'tests_fail', 'red_to_green',
    'commit', 'danger_command', 'scary_ask', 'ctx_90', 'double_kill' }) do
    assert(game.fired[want] and game.fired[want] > (before[want] or 0), 'did not fire: ' .. want)
  end
  require('up.combo').finish()
  T.sleep(3500) -- let banners and particles settle before the next test
end)


T.test('xp: everything earns XP, levels climb a title ladder, the bar starts 20% full', function()
  local xp, events, combo = require('up.xp'), require('up.events'), require('up.combo')
  xp.sandbox(true)
  local st = xp.state()
  T.eq(st.level, 1, 'fresh level')
  T.eq(st.xp, math.floor(xp.need(1) * 0.2), 'endowed progress: 20% of the first level')
  assert(xp.need(1) < xp.need(5) and xp.need(5) < xp.need(20), 'levels get slower')
  T.eq(xp.title(1), 'Prompt Intern', 'first title')
  T.eq(xp.title(10), '10x Vibe Lord', 'level 10')
  T.eq(xp.title(11), '10x Vibe Lord II', 'between titles: roman numerals')
  local seen = {}
  local function spy(e) seen[#seen + 1] = e end
  events.on('up.level', spy)
  -- base XP from the event stream
  local function hook(kind, p) p = p or {}; p.hook_event_name = kind; p.session_id = 'xp-1'; events.emit({ src = 'hook', sid = 'xp-1', kind = kind, d = events.slim_hook(p), raw = p }) end
  local before = st.total
  hook('UserPromptSubmit', { prompt = 'hello there friend' })
  hook('PreToolUse', { tool_name = 'Edit', tool_use_id = 'x1', tool_input = { file_path = '/x/a' } })
  hook('PostToolUse', { tool_name = 'Edit', tool_use_id = 'x1', tool_input = { file_path = '/x/a' }, tool_response = { structuredPatch = { { lines = { '+a', '+b' } } } } })
  hook('Stop', {})
  T.sleep(100)
  assert(st.total > before, 'prompt, tool and turn earned XP')
  -- a level up, then a promotion (new title) at level 2
  T.sleep(300) -- let the game's own rules pay out first
  combo.state = { n = 0, hits = 0, score = 0, last = 0, started = 0 }
  local lv0 = st.level
  xp.award(xp.need(st.level) - st.xp, 'test')
  T.eq(st.level, lv0 + 1, 'leveled up')
  T.eq(seen[#seen].d.level, lv0 + 1, 'up.level emitted')
  T.eq(seen[#seen].d.new_title, xp.title(lv0 + 1), 'promoted (a new title every level up to 10)')
  -- several levels in one go
  xp.award(xp.need(st.level) - st.xp + xp.need(st.level + 1) + 5, 'test')
  T.eq(st.level, lv0 + 3, 'multi level')
  -- the combo multiplies XP (+10% per step)
  combo.state = { n = 5, hits = 0, score = 0, last = vim.uv.now(), started = vim.uv.now() }
  T.eq(xp.award(100, 'test'), 150, 'combo x5 gives +50%')
  combo.state = { n = 0, hits = 0, score = 0, last = 0, started = 0 }
  -- the sidebar shows it
  require('up.sessions').open_sidebar()
  require('up.sessions').render()
  local side = table.concat(T.lines(require('up.sessions').side_buf), '\n')
  assert(side:find('LV ' .. st.level .. ' ' .. vim.pesc(xp.title(st.level)), 1), 'sidebar level line')
  assert(side:find('▰'), 'sidebar xp bar')
  events.off('up.level', spy)
  xp.sandbox(false)
  T.note('need: L1 %d, L5 %d, L10 %d, L20 %d XP', xp.need(1), xp.need(5), xp.need(10), xp.need(20))
end)

T.test('xp: game rules pay XP, level ups get LEVEL UP / PROMOTED', function()
  local xp, game, banner = require('up.xp'), require('up.game'), require('up.banner')
  xp.sandbox(true)
  local texts = {}
  local orig = banner.show
  banner.show = function(t, o) texts[#texts + 1] = t; return orig(t, o) end
  local st = xp.state()
  local t0 = st.total
  require('up.events').emit({ src = 'up', sid = 'xp-g', kind = 'up.combo', d = { n = 5, score = 1 } })
  T.sleep(200)
  assert(st.total - t0 >= xp.RULE_XP.combo_5, 'combo x5 paid XP')
  xp.award(xp.need(st.level) - st.xp, 'test')
  T.wait(1500, function() return vim.tbl_contains(texts, 'LEVEL UP') and vim.tbl_contains(texts, 'PROMOTED') end, 'level up banners')
  banner.show = orig
  banner.clear()
  xp.sandbox(false)
end)


T.test('resume: the picker reads transcripts (head for cwd and prompt, tail for title)', function()
  local R, sessions = require('up.resume'), require('up.sessions')
  fresh()
  local dir = vim.fn.tempname()
  local old_env = vim.env.CLAUDE_CONFIG_DIR
  vim.env.CLAUDE_CONFIG_DIR = dir
  local proj = dir .. '/projects/-tmp-proj'
  vim.fn.mkdir(proj, 'p')
  local id1, id2 = '11111111-2222-3333-4444-555555555555', '66666666-7777-8888-9999-aaaaaaaaaaaa'
  local cwd = vim.fn.tempname()
  vim.fn.mkdir(cwd, 'p')
  local function write(id, lines, age)
    local f = assert(io.open(proj .. '/' .. id .. '.jsonl', 'w'))
    for _, l in ipairs(lines) do f:write(vim.json.encode(l) .. '\n') end
    f:close()
    vim.uv.fs_utime(proj .. '/' .. id .. '.jsonl', os.time() - age, os.time() - age)
  end
  write(id1, {
    { type = 'mode', sessionId = id1 },
    { type = 'user', cwd = cwd, isMeta = true, message = { role = 'user', content = '<command-name>/clear</command-name>' } },
    { type = 'user', cwd = cwd, message = { role = 'user', content = { { type = 'text', text = 'build the   thing' } } } },
    { type = 'ai-title', aiTitle = 'Old title' }, { type = 'ai-title', aiTitle = 'Build the thing' },
  }, 3600)
  write(id2, { { type = 'user', cwd = cwd, message = { role = 'user', content = 'second one' } } }, 10)
  local list = R.list({ agent = 'claude' }) -- other agents' real stores stay out of it
  vim.env.CLAUDE_CONFIG_DIR = old_env
  T.eq(#list, 2, 'both sessions')
  T.eq(list[1].id, id2, 'newest first')
  T.eq(list[2].title, 'Build the thing', 'latest title wins')
  T.eq(list[2].first, 'build the thing', 'first real prompt (whitespace squeezed)')
  T.eq(list[2].cwd, cwd, 'cwd')
  assert(R.label(list[2]):find('1h ago') and R.label(list[2]):find('Build the thing'), R.label(list[2]))
  -- opening runs `claude --resume <id>` in that folder and keeps the id
  local s = sessions.new({ resume = id1, cwd = cwd, name = 'resumed', bin = 'echo' })
  T.eq(s.id, id1, 'keeps the id')
  T.wait(3000, function() return sessions.screen(s):find('--resume ' .. id1, 1, true) end, 'claude --resume <id>')
  assert(not sessions.screen(s):find('session%-id'), 'no new session id')
  T.eq(s.cwd, cwd, 'runs in the session folder')
  fresh()
end)


T.test('achievements: unlock once from rules, counts, stats, levels and slots; pay XP; slide up; list', function()
  local ach, events, xp = require('up.achievements'), require('up.events'), require('up.xp')
  ach.sandbox(true)
  xp.sandbox(true)
  local got = {}
  local function spy(e) got[#got + 1] = e.d.id end
  events.on('up.achievement', spy)
  local x0 = xp.state().total
  ach.rule('tilt')
  T.eq(got[#got], 'tilted', 'rule unlock')
  assert(xp.state().total - x0 >= ach.RARITY.common.xp, 'paid XP')
  for _ = 1, 3 do ach.rule('tilt') end
  assert(not ach.unlocked('protilt'), 'count not reached yet')
  ach.rule('tilt')
  T.eq(got[#got], 'protilt', 'count unlock at 5')
  local n = #got
  ach.rule('tilt')
  T.eq(#got, n, 'never twice')
  ach.check_level(5)
  assert(ach.unlocked('lv5') and not ach.unlocked('lv10'), 'level unlock')
  events.emit({ src = 'up', kind = 'up.slot', d = { outcome = 'jackpot' } })
  assert(ach.unlocked('seven'), 'slot unlock')
  require('up.stats').store.alltime.prompts = math.max(1, require('up.stats').store.alltime.prompts)
  ach.check_stats()
  assert(ach.unlocked('hello'), 'stat unlock')
  -- the box slides up from the bottom
  local box
  T.wait(2000, function()
    for _, w in ipairs(api.nvim_list_wins()) do
      local b = api.nvim_win_get_buf(w)
      if table.concat(api.nvim_buf_get_lines(b, 0, -1, false), ' '):find('ACHIEVEMENT UNLOCKED') then box = w end
    end
    return box and api.nvim_win_get_height(box) == 4
  end, 'unlock box at full height')
  -- the list: unlocked starred, secret ones hidden
  local lw = ach.toggle_list()
  local text = table.concat(T.lines(api.nvim_win_get_buf(lw)), '\n')
  assert(text:find('★ Tilted'), 'unlocked shows')
  assert(text:find('☆ %?%?%?'), 'secret hidden')
  assert(not text:find('Octopus'), 'secret name not revealed')
  local have, total = ach.count()
  T.note('%d/%d unlocked in the sandbox; %d achievements in all', have, total, #ach.LIST)
  ach.toggle_list()
  events.off('up.achievement', spy)
  ach.sandbox(false)
  xp.sandbox(false)
end)


T.test('app: Alt-q asks first while agents work; Alt-r saves Claude sessions and brings them back', function()
  local orig_find = require('up.resume').find
  require('up.resume').find = function() return '/transcript' end -- test sessions have none
  local app, sessions, stats, resume = require('up.app'), require('up.sessions'), require('up.stats'), require('up.resume')
  fresh()
  -- a "claude" session (fake binary) and a fake agent (not restored)
  local c = sessions.new({ name = 'real', bin = 'sh', args = {} })
  T.eq(c.agent, 'claude', 'a Claude Code session (fake binary)')
  local f = require('up.demo').fake({ name = 'fake' })
  stats.set_state(stats.session(c.id), 'busy')
  local toasts = {}
  local orig = require('up.banner').toast
  require('up.banner').toast = function(t, o) toasts[#toasts + 1] = t; return orig(t, o) end
  local quit = false
  local orig_cmd = vim.cmd
  -- quitting while busy only warns
  T.eq(#app.busy(), 1, 'one agent busy')
  local origq = app.quit
  T.eq(app.restart({ dry = true }), false, 'restart asks first while busy')
  assert(toasts[#toasts]:find('real still working'), 'warning names the busy agent: ' .. tostring(toasts[#toasts]))
  T.eq(app.restart({ dry = true }), true, 'a second press goes ahead')
  require('up.banner').toast = orig
  local saved = vim.json.decode(io.open(app.restart_file()):read('*a'))
  T.eq(#saved.sessions, 1, 'only Claude sessions are saved')
  T.eq(saved.sessions[1].id, c.id, 'with their id')
  -- restore (in a fresh instance nothing is open yet): resume.open per saved session
  sessions.close_all()
  sessions.list, sessions.cur, sessions.by_id = {}, 0, {}
  local opened = {}
  local orig_open = resume.open
  resume.open = function(info) opened[#opened + 1] = info.id; return { id = info.id } end
  app.restore()
  T.wait(2000, function() return app.restored ~= nil end, 'restore done')
  resume.open = orig_open
  T.eq(table.concat(opened, ','), c.id, 'resumed the saved session')
  assert(not io.open(app.restart_file()), 'restart file consumed')
  -- a session is "in use" only by a real claude process, not by our own launcher
  assert(not resume.in_use('00000000-dead-beef-0000-000000000000'), 'unknown id not in use')
  require('up.resume').find = orig_find
  fresh()
end)


T.test('app: the workspace (your set of Claude sessions) is kept and Alt-c brings it back', function()
  local orig_find = require('up.resume').find
  require('up.resume').find = function() return '/transcript' end -- test sessions have none
  local app, sessions, resume = require('up.app'), require('up.sessions'), require('up.resume')
  fresh()
  os.remove(app.workspace_file())
  sessions.open_sidebar()
  local a = sessions.new({ name = 'one', bin = 'cat', args = {} })
  local b = sessions.new({ name = 'two', bin = 'cat', args = {} })
  local f = require('up.demo').fake({ name = 'fake' }) -- not a Claude session: not kept
  sessions.switch(sessions.index(a))
  app.save_workspace()
  local ws = app.workspace()
  T.eq(#ws.sessions, 2, 'two Claude sessions kept')
  T.eq(ws.sessions[1].id .. ws.sessions[2].id, a.id .. b.id, 'in order')
  assert(ws.sessions[1].current, 'which one was in front')
  -- closing one updates the set
  sessions.close(b, { force = true })
  T.wait(1000, function() return #app.workspace().sessions == 1 end, 'set updated on close')
  -- quitting with nothing open keeps the last set
  sessions.close_all()
  sessions.list, sessions.cur, sessions.by_id = {}, 0, {}
  app.save_workspace({ keep_if_empty = true })
  T.eq(#app.workspace().sessions, 1, 'empty quit keeps the set')
  -- continue: every saved session is resumed
  local opened = {}
  local orig = resume.open
  resume.open = function(info) opened[#opened + 1] = info.id; return nil end
  app.continue()
  T.wait(3000, function() return app.restored ~= nil end, 'continue done')
  resume.open = orig
  T.eq(table.concat(opened, ','), a.id, 'resumed the saved set')
  -- prompt-less sessions are skipped, and saying so; all open already: says so
  local toasts = {}
  local orig_toast = require('up.banner').toast
  require('up.banner').toast = function(t, o) toasts[#toasts + 1] = t; return orig_toast(t, o) end
  require('up.resume').find = function() return nil end
  app.resume_all({ { id = 'never-prompted', cwd = '/tmp' } }, 'continued')
  T.wait(2000, function() return app.restored ~= nil end, 'skip done')
  assert(table.concat(toasts, '|'):find('never got a prompt'), 'explains the skip')
  require('up.resume').find = function() return '/transcript' end
  local c = sessions.new({ name = 'open', bin = 'cat', args = {} })
  app.resume_all({ { id = c.id, cwd = '/tmp' } }, 'continued')
  T.wait(2000, function() return app.restored ~= nil end, 'all-open done')
  assert(table.concat(toasts, '|'):find('already open'), 'says it is all open already')
  -- nothing saved: offers the picker instead
  os.remove(app.workspace_file())
  local picked = false
  local orig_cmd = require('up.resume').command
  require('up.resume').command = function() picked = true end
  app.continue()
  require('up.resume').command = orig_cmd
  require('up.banner').toast = orig_toast
  assert(picked, 'falls back to the picker')
  require('up.resume').find = orig_find
  fresh()
end)


T.test('human: the switch ladder runs all the way to 120 in one burst, and resets when calm', function()
  local human, events, game = require('up.human'), require('up.events'), require('up.game')
  local steps = {}
  local function spy(e) steps[#steps + 1] = e.d.n end
  events.on('up.switch_frenzy', spy)
  local before = vim.deepcopy(game.fired)
  local gap = human.BURST_GAP
  human.BURST_GAP = 400
  T.sleep(500) -- start a fresh burst
  -- rotate through three sessions (back and forth between two would also be ping-pong)
  for i = 1, 125 do human.switched('ladder-a' .. (i % 3), 'ladder-a' .. ((i + 1) % 3)) end
  T.eq(table.concat(steps, ','), table.concat(human.FRENZY, ','), 'every rung once, in order')
  T.sleep(600) -- calm: the next burst starts over
  for i = 1, 5 do human.switched('ladder-b' .. (i % 3), 'ladder-b' .. ((i + 1) % 3)) end
  T.eq(steps[#steps], 5, 'a new burst starts at the bottom')
  human.BURST_GAP = gap
  human.calm()
  events.off('up.switch_frenzy', spy)
  T.sleep(300)
  for _, k in ipairs({ 'zapping', 'spin_cycle', 'centrifuge', 'vertigo' }) do
    assert((game.fired[k] or 0) > (before[k] or 0), 'did not fire: ' .. k)
  end
  require('up.banner').clear()
end)


T.test('human: Ctrl-Enter on a queued prompt is SEND NOW (and only then)', function()
  local sessions, stats, events, human = require('up.sessions'), require('up.stats'), require('up.events'), require('up.human')
  local banner = require('up.banner')
  fresh()
  sessions.open_sidebar()
  local s = sessions.new({ name = 'busy-one', cmd = { 'sh', '-c', 'exec cat' } })
  local seen = {}
  local function spy(e) seen[#seen + 1] = e.kind .. ':' .. (e.d.n or e.d.queued or '') end
  events.on('up.queued', spy)
  events.on('up.send_now', spy)
  local shown = {}
  local orig = banner.show
  banner.show = function(t, o) shown[#shown + 1] = t; return orig(t, o) end
  sessions.switch(sessions.index(s))
  vim.cmd.startinsert()
  T.sleep(100)
  -- nothing queued yet: Ctrl-Enter is just a key
  api.nvim_input('<C-CR>')
  T.sleep(100)
  T.eq(#seen, 0, 'no queue, no SEND NOW')
  -- the agent works; a prompt sent now waits in line
  stats.set_state(stats.session(s.id), 'busy')
  api.nvim_input('also fix the tests<CR>')
  T.wait(1000, function() return #seen == 1 end, 'queued')
  T.eq(seen[1], 'up.queued:1', 'one queued')
  api.nvim_input('<C-CR>')
  T.wait(1000, function() return #seen == 2 end, 'send now')
  T.eq(seen[2], 'up.send_now:1', 'SEND NOW with the queued prompt')
  T.wait(1000, function() return vim.tbl_contains(shown, 'SEND NOW') end, 'the slam')
  T.eq(human.queued[s.id], 0, 'the queue is spent')
  api.nvim_input('<C-CR>')
  T.sleep(150)
  T.eq(#seen, 2, 'nothing left to force')
  -- a finished turn clears what was queued
  api.nvim_input('one more<CR>')
  T.wait(1000, function() return (human.queued[s.id] or 0) == 1 end, 'queued again')
  events.emit({ src = 'up', sid = s.id, kind = 'up.turn_done', d = {} })
  T.eq(human.queued[s.id], nil, 'cleared when the turn ends')
  banner.show = orig
  events.off('up.queued', spy)
  events.off('up.send_now', spy)
  vim.cmd.stopinsert()
  banner.clear()
  fresh()
end)

T.test('telemetry: hooks arrive over HTTP; wrong token is rejected', function()
  local events = require('up.events')
  local telemetry = require('up.telemetry')
  telemetry.start()
  local got
  local fn = events.on('UserPromptSubmit', function(e) got = e end)
  local t0 = uv.hrtime()
  local r = post('/hook', vim.json.encode({ hook_event_name = 'UserPromptSubmit', session_id = 'tel-1', prompt = 'hello there' }))
  T.eq(vim.trim(r.stdout), '200', 'status')
  T.wait(2000, function() return got end, 'event')
  T.note('hook -> event in %.1fms (includes curl startup)', (uv.hrtime() - t0) / 1e6)
  T.eq(got.d.prompt_len, 11, 'prompt length')
  got = nil
  r = post('/hook', vim.json.encode({ hook_event_name = 'UserPromptSubmit', session_id = 'tel-1', prompt = 'x' }), 'wrong')
  T.eq(vim.trim(r.stdout), '401', 'bad token status')
  T.sleep(200)
  assert(got == nil, 'event from a bad token got through')
  events.off('UserPromptSubmit', fn)
  -- Claude Code's settings: http hooks for every event, curl status line, and OTel env
  local claude = require('up.agents.claude')
  local st = vim.json.decode(claude.settings('2.1.332'))
  T.eq(vim.tbl_count(st.hooks), #claude.EVENTS, 'hook events')
  assert(st.hooks.Interrupt == nil, 'Interrupt must be gated on 2.1.335')
  assert(vim.json.decode(claude.settings('2.1.340')).hooks.Interrupt, 'Interrupt on new versions')
  T.eq(st.hooks.PostToolUse[1].hooks[1].type, 'http', 'hook type')
  local env = telemetry.env()
  T.eq(env.OTEL_EXPORTER_OTLP_PROTOCOL, 'http/json', 'otel protocol')
  T.eq(claude.env().CLAUDE_CODE_ENABLE_TELEMETRY, '1', 'Claude Code telemetry on for our sessions')
  local cmd = table.concat(claude.command({ id = 'abc', resume = false }, {}), ' ')
  assert(cmd:find('--session-id abc', 1, true) and cmd:find('--settings', 1, true), cmd)
  cmd = table.concat(claude.command({ id = 'abc', resume = true }, { args = { '--model', 'haiku' } }), ' ')
  assert(cmd:find('--resume abc', 1, true) and cmd:find('--model haiku', 1, true), cmd)
end)

T.test('update: versions compare, a newer release toasts once a day, source checkouts are left alone', function()
  local update, banner = require('up.update'), require('up.banner')
  T.eq(update.newer('v0.1.10', 'v0.1.9'), true, '10 > 9, not text order')
  T.eq(update.newer('v0.2.0', 'v0.1.99'), true, 'minor beats patch')
  T.eq(update.newer('v0.1.1', 'v0.1.1'), false, 'same is not newer')
  T.eq(update.newer('v0.1.0', 'v0.1.1'), false, 'older is not newer')
  T.eq(update.newer('garbage', 'v0.1.1'), false, 'unparsable is never newer')
  local toasts = {}
  local orig_toast, orig_fetch, orig_current = banner.toast, update.fetch_latest, update.current
  banner.toast = function(t) toasts[#toasts + 1] = t end
  local fetched = 0
  update.fetch_latest = function(cb) fetched = fetched + 1; cb('v9.9.9') end
  os.remove(vim.fn.stdpath('state') .. '/update.json')
  -- a source checkout (no VERSION): nothing at all
  update.current = function() return nil end
  update.check()
  T.eq(fetched, 0, 'source checkout: no network')
  -- an installed release: looks, toasts, then not again the same day
  update.current = function() return 'v0.1.1' end
  update.check()
  T.wait(1000, function() return #toasts == 1 end, 'toast')
  assert(toasts[1]:find('v9.9.9 is out') and toasts[1]:find('ultraprompt update'), toasts[1])
  update.check()
  T.eq(fetched, 1, 'once a day')
  update.check({ force = true })
  T.eq(fetched, 2, 'force looks again')
  -- up to date: no toast
  update.fetch_latest = function(cb) cb('v0.1.1') end
  local n = #toasts
  update.check({ force = true })
  T.sleep(100)
  T.eq(#toasts, n, 'no toast when current')
  vim.env.UP_NO_UPDATE_CHECK = '1'
  update.check({ force = true })
  T.eq(#toasts, n, 'turned off')
  vim.env.UP_NO_UPDATE_CHECK = nil
  banner.toast, update.fetch_latest, update.current = orig_toast, orig_fetch, orig_current
  os.remove(vim.fn.stdpath('state') .. '/update.json')
end)

T.test('windows: one project each, flip, the strip, save and restore, news and combos across windows', function()
  local windows, sessions, stats, events, game, news, app, resume =
    require('up.windows'), require('up.sessions'), require('up.stats'), require('up.events'), require('up.game'),
    require('up.news'), require('up.app'), require('up.resume')
  fresh()
  T.eq(#windows.list, 1, 'one window to start')
  sessions.open_sidebar()
  local a = sessions.new({ name = 'here', cmd = { 'sh', '-c', 'exec cat' } })
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  local w2 = windows.new(dir, 'blog')
  T.eq(windows.cur, 2, 'new window in front')
  T.eq(#sessions.list, 0, 'its own (empty) session list')
  assert(sessions.sidebar_open(), 'its own sidebar')
  T.eq(vim.fn.resolve(vim.fn.getcwd()), vim.fn.resolve(dir), 'tab-local folder: new agents start in the project')
  local b = sessions.new({ name = 'there', cmd = { 'sh', '-c', 'exec cat' } })
  windows.prev()
  T.eq(windows.cur, 1, 'Alt-h back')
  T.eq(sessions.list[1].name, 'here', 'first window sessions back')
  T.eq(select(2, windows.of_session(b.id)), 2, 'found across windows')
  T.eq(#windows.all_sessions(), 2, 'all sessions')
  stats.set_state(stats.session(b.id), 'waiting')
  local strip = windows.strip()
  assert(strip:find('2 blog', 1, true) and strip:find('‼1', 1, true), strip)
  -- an agent in the other window: the news crawl, not for this one
  local pushed = {}
  local orig_push = news.push
  news.push = function(h) pushed[#pushed + 1] = h end
  events.emit({ src = 'up', sid = b.id, kind = 'up.turn_done', d = {} })
  -- (the 'needs you' above makes the news too: rules run on the next tick)
  T.wait(1000, function() return #pushed >= 1 end, 'news about the other window')
  for _, h in ipairs(pushed) do assert(h:find('blog', 1, true), h) end
  local n = #pushed
  events.emit({ src = 'up', sid = a.id, kind = 'up.turn_done', d = {} })
  T.sleep(200)
  T.eq(#pushed, n, 'no news about the window you are in')
  -- two windows finished within seconds: a crossover; both busy: an empire
  T.wait(1000, function() return vim.tbl_contains(game.log, 'crossover') end, 'CROSSOVER EPISODE')
  stats.set_state(stats.session(a.id), 'busy')
  stats.set_state(stats.session(b.id), 'busy')
  T.wait(1000, function() return vim.tbl_contains(game.log, 'empire') end, 'EMPIRE')
  -- nothing running anywhere: GHOST TOWN instead of the slack toast
  stats.set_state(stats.session(a.id), 'idle')
  stats.set_state(stats.session(b.id), 'idle')
  game.slack_reset()
  T.eq(game.slack_tick(vim.uv.now() + game.SLACK_MS[1]), 1, 'slack step 1')
  T.eq(game.log[#game.log], 'ghost_town', 'GHOST TOWN with two windows')
  news.push = orig_push
  -- save: every window's sessions, with their window
  local orig_find = resume.find
  resume.find = function() return '/transcript' end
  a.agent, b.agent = 'claude', 'claude' -- resumable for the snapshot
  local snap = app.snapshot()
  T.eq(#snap, 2, 'both windows saved')
  local by_name = {}
  for _, x in ipairs(snap) do by_name[x.name] = x end
  T.eq(by_name.here.win, 1, 'first window')
  T.eq(by_name.there.win, 2, 'second window')
  T.eq(by_name.there.window_cwd, w2.cwd, 'with its folder')
  -- restore: the second window comes back (by folder) with its session
  windows.switch(2)
  windows.close()
  T.eq(#windows.list, 1, 'closed')
  local orig_open = resume.open
  local opened = {}
  resume.open = function(info)
    opened[#opened + 1] = { id = info.id, win = windows.cur }
    return sessions.new({ name = info.title, cmd = { 'sh', '-c', 'exec cat' } })
  end
  sessions.close_all()
  sessions.list, sessions.cur, sessions.by_id = {}, 0, {}
  app.resume_all(snap, 'continued')
  T.wait(3000, function() return app.restored ~= nil end, 'restored')
  T.eq(#windows.list, 2, 'the second window is back')
  T.eq(windows.list[2].cwd, w2.cwd, 'for the same folder')
  local wins = {}
  for _, o in ipairs(opened) do wins[o.id] = o.win end
  T.eq(wins[a.id], 1, 'here: first window')
  T.eq(wins[b.id], 2, 'there: second window')
  -- a window none of whose agents can be resumed (never prompted, or none
  -- yet) is saved and comes back too; two on one folder stay two
  resume.find = function(id) return id == a.id and '/transcript' or nil end
  local w3 = windows.new(dir, 'blog again')
  windows.switch(2)
  T.eq(app.restart({ force = true, dry = true }), true, 'saved for a restart')
  local saved = vim.json.decode(io.open(app.restart_file()):read('*a'))
  T.eq(#saved.sessions, 0, 'no agent of this window set can be resumed here')
  T.eq(#saved.windows, 3, 'all three windows saved')
  while #windows.list > 1 do windows.switch(#windows.list); windows.close() end
  app.restore()
  T.wait(3000, function() return app.restored ~= nil end, 'restarted')
  T.eq(table.concat(vim.tbl_map(function(w) return w.name end, windows.list), ','), saved.windows[1].name .. ',blog,blog again', 'windows back, in order')
  T.eq(windows.list[3].cwd, w3.cwd, 'with their folders')
  T.eq(windows.cur, 2, 'the one you were in, in front')
  app.restarting = nil
  resume.open, resume.find = orig_open, orig_find
  -- tidy: back to one window
  while #windows.list > 1 do windows.switch(#windows.list); windows.close() end
  fresh()
end)

T.test('windows: Alt-Shift-x closes this window, asks again while its agents work; the last one stays', function()
  local windows, sessions, stats, banner = require('up.windows'), require('up.sessions'), require('up.stats'), require('up.banner')
  fresh()
  local key = vim.fn.maparg('<A-X>', 't', false, true)
  assert(key.callback, 'Alt-Shift-x is mapped')
  local toasts, orig_toast = {}, banner.toast
  banner.toast = function(msg, ...) toasts[#toasts + 1] = msg; return orig_toast(msg, ...) end
  local ok, err = pcall(function()
    sessions.open_sidebar()
    local here = sessions.new({ name = 'here', cmd = { 'sh', '-c', 'exec cat' } })
    key.callback()
    T.eq(#windows.list, 1, 'the last window stays')
    assert(toasts[#toasts]:find('Alt-q', 1, true), toasts[#toasts])
    -- a busy agent in another window doesn't hold this one up
    stats.set_state(stats.session(here.id), 'busy')
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, 'p')
    windows.new(dir, 'idle-one')
    sessions.new({ name = 'idle', cmd = { 'sh', '-c', 'exec cat' } })
    key.callback()
    T.eq(#windows.list, 1, 'idle window closes at once')
    T.eq(windows.cur, 1, 'back to the first')
    -- its own busy agent: asks first, the second press closes
    windows.new(dir, 'busy-one')
    local busy = sessions.new({ name = 'busy', cmd = { 'sh', '-c', 'exec cat' } })
    local pid = vim.fn.jobpid(busy.job)
    stats.set_state(stats.session(busy.id), 'waiting')
    key.callback()
    T.eq(#windows.list, 2, 'asks first')
    assert(toasts[#toasts]:find('busy still working', 1, true) and toasts[#toasts]:find('Alt-Shift-x again', 1, true), toasts[#toasts])
    key.callback()
    T.eq(#windows.list, 1, 'second press closes')
    T.wait(3000, function() return not require('up.reaper').alive(pid) end, 'its agent ended')
    T.eq(sessions.list[1], here, 'the first window is untouched')
  end)
  banner.toast = orig_toast
  while #windows.list > 1 do windows.switch(#windows.list); windows.close() end
  vim.cmd.stopinsert()
  fresh()
  assert(ok, err)
end)

T.test('windows: effects come along when you flip, mid-animation, and end as usual; menus stay', function()
  local windows, sessions, banner, juice, news, galaxy = require('up.windows'), require('up.sessions'), require('up.banner'),
    require('up.juice'), require('up.news'), require('up.galaxy')
  fresh()
  sessions.open_sidebar()
  local function floats(tab)
    local out = {}
    for _, w in ipairs(api.nvim_tabpage_list_wins(tab)) do
      if api.nvim_win_get_config(w).relative ~= '' then out[#out + 1] = w end
    end
    table.sort(out)
    return out
  end
  local function on_screen(text)
    vim.cmd('redraw')
    for r = 1, vim.o.lines do
      local l = {}
      for c = 1, vim.o.columns do l[c] = vim.fn.screenstring(r, c) end
      if table.concat(l):find(text, 1, true) then return true end
    end
    return false
  end
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  local tab1 = api.nvim_get_current_tabpage()
  -- one of each: a banner, a toast, the news, coins, a character, the dashboard
  local ban = banner.show('FOLLOW ME', { now = true, style = 'slam', ms = 2600, anchor = 'top' })
  local toast = banner.toast('toast comes along', { ms = 2600 })
  news.push('news comes along')
  juice.coins({ n = 20 })
  local said
  local gal = galaxy.speak({ 'One line.' }, { on_done = function() said = true end })
  require('up.dashboard').open()
  T.wait(1000, function() return juice.layer_win() and ban.frames > 2 and gal.frames > 2 end, 'all running')
  local had = floats(tab1)
  assert(#had >= 6, 'expected six floats or more, got ' .. #had)
  local place = api.nvim_win_get_config(toast.win)
  -- a window opened while they run, then back and forth
  windows.new(dir, 'elsewhere')
  local tab2 = api.nvim_get_current_tabpage()
  T.eq(#floats(tab1), 0, 'nothing left behind')
  for _, w in ipairs({ ban.win, toast.win, gal.win, juice.layer_win() }) do T.eq(api.nvim_win_get_tabpage(w), tab2, 'came along') end
  local now = api.nvim_win_get_config(toast.win)
  for _, k in ipairs({ 'row', 'col', 'width', 'zindex' }) do T.eq(now[k], place[k], 'same ' .. k) end
  assert(on_screen('toast comes along'), 'really on the screen')
  T.eq(api.nvim_win_get_config(0).relative, '', 'the keyboard is not in an effect')
  local f1, f2 = ban.frames, gal.frames
  T.wait(1000, function() return ban.frames > f1 + 2 and gal.frames > f2 + 2 end, 'still moving')
  windows.prev()
  T.eq(#floats(tab2), 0, 'and back')
  T.eq(api.nvim_win_get_tabpage(gal.win), tab1, 'the character too')
  -- closing the window they are in doesn't take them away
  windows.next()
  windows.close()
  T.eq(#windows.list, 1, 'closed')
  assert(api.nvim_win_is_valid(gal.win) and api.nvim_win_get_tabpage(gal.win) == tab1, 'the character survives its window')
  require('up.dashboard').close()
  T.wait(20000, function() return said end, 'it finishes its line')
  news.stop()
  -- (other tests may have left a queue of achievements: those come and go)
  for _, w in ipairs(had) do
    if not vim.wait(8000, function() return not api.nvim_win_is_valid(w) end, 50) then
      local c = api.nvim_win_get_config(w)
      error(string.format('still on screen: zindex %d, %dx%d, %s', c.zindex, c.width, c.height, vim.trim(drawn(api.nvim_win_get_buf(w))):sub(1, 120)))
    end
  end
  -- a menu has the keyboard: it stays in its window
  local menu = require('up.menu').select({ 'a', 'b' }, { prompt = 'Pick:' }, function() end)
  windows.new(dir, 'elsewhere')
  T.eq(api.nvim_win_get_tabpage(menu), tab1, 'the menu stayed')
  windows.close()
  api.nvim_win_close(menu, true)
  fresh()
end)

T.test('psychic: flip windows while it moves your sessions: the other window is left alone, yours put back', function()
  local windows, sessions, psychic = require('up.windows'), require('up.sessions'), require('up.psychic')
  fresh()
  sessions.open_sidebar()
  local cat = { 'sh', '-c', 'exec cat' }
  for i = 1, 3 do sessions.new({ name = 'a' .. i, cmd = cat }) end
  sessions.switch(1)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  windows.new(dir, 'elsewhere')
  for i = 1, 3 do sessions.new({ name = 'b' .. i, cmd = cat }) end
  sessions.switch(2)
  windows.prev()
  local done
  psychic.telekinesis(function() done = true end)
  T.wait(3000, function() return sessions.cur == 2 end, 'it moved one')
  windows.next()
  T.wait(6000, function() return done end, 'done')
  T.eq(sessions.cur, 2, 'the other window was not touched')
  windows.prev()
  T.wait(1000, function() return sessions.cur == 1 end, 'back on your session')
  T.sleep(100)
  sessions.switch(3)
  windows.next()
  windows.prev()
  T.sleep(100)
  T.eq(sessions.cur, 3, 'only once')
  windows.next()
  windows.close()
  fresh()
end)

T.test('menu: the floating picker moves with j/k, picks with Enter or a number, cancels with Esc', function()
  local menu = require('up.menu')
  T.eq(vim.ui.select, menu.select, 'it is the app-wide vim.ui.select')
  local from = api.nvim_get_current_win()
  local got, idx, calls = nil, nil, 0
  local function open()
    got, idx = nil, nil
    return menu.select({ 'alpha', 'beta', 'gamma' }, { prompt = 'Pick:' }, function(c, i) got, idx, calls = c, i, calls + 1 end)
  end
  local win = open()
  T.eq(api.nvim_get_current_win(), win, 'menu has the keyboard')
  T.eq(api.nvim_win_get_config(win).title[1][1], ' Pick ', 'prompt as the title')
  api.nvim_input('jj<CR>')
  T.wait(1000, function() return got end, 'picked with Enter')
  T.eq(got, 'gamma', 'two down')
  T.eq(api.nvim_get_current_win(), from, 'back where you were')
  assert(not api.nvim_win_is_valid(win), 'menu closed')
  open()
  api.nvim_input('2')
  T.wait(1000, function() return got end, 'picked by number')
  T.eq(idx, 2, 'number picks directly')
  local n = calls
  open()
  api.nvim_input('<Esc>')
  T.wait(1000, function() return calls > n end, 'cancel answers once')
  T.eq(got, nil, 'Esc cancels')
end)

T.test("agents: Alt-n asks which installed agent, last used first; don't ask again opens that one", function()
  local agents = require('up.agents')
  local p = agents.prefs()
  local saved = { last = p.last, ask = p.ask }
  local orig_avail, orig_select, orig_notify = agents.available, vim.ui.select, vim.notify
  local installed = { claude = true, codex = true, antigravity = true }
  agents.available = function(a) return installed[a.name] == true end
  local asked, got
  local pick -- which item the "user" picks: a function(items) -> item
  vim.ui.select = function(items, o, on_choice)
    asked = vim.tbl_map(o.format_item, items)
    on_choice(pick(items))
  end
  local function choose(opts) got = nil; asked = nil; agents.choose(function(n) got = n end, opts) end
  agents.set_ask(true)
  agents.remember('codex')
  -- only installed agents, last used on top, then "don't ask again"
  pick = function(items) return items[3] end
  choose()
  T.eq(asked[1], 'Codex  · last used', 'last used first')
  T.eq(asked[2], 'Claude Code', 'then the usual order')
  T.eq(asked[3], 'Antigravity', 'only installed ones')
  T.eq(#asked, 4, 'three agents + the opt-out')
  assert(asked[4]:find("Don't ask again") and asked[4]:find('Codex'), asked[4])
  T.eq(got, 'antigravity', 'picked agent starts')
  -- escape cancels: nothing starts
  pick = function() return nil end
  choose()
  T.eq(got, nil, 'cancel starts nothing')
  -- don't ask again: opens the last used one now and from then on
  pick = function(items) return items[#items] end
  choose()
  T.eq(got, 'codex', "don't ask again opens the last used one")
  T.eq(agents.prefs().ask, false, 'remembered')
  choose()
  T.eq(asked, nil, 'no question any more')
  T.eq(got, 'codex', 'straight to it')
  -- Alt-Shift-n still asks
  pick = function(items) return items[2] end
  choose({ ask = true })
  assert(asked, 'asks when forced')
  T.eq(got, 'claude', 'forced pick')
  -- the last used one got uninstalled: falls back to the first installed
  installed.codex = nil
  choose()
  T.eq(got, 'claude', 'falls back when the last one is gone')
  -- one installed: no question; none: says so, starts nothing
  installed = { claude = true }
  agents.set_ask(true)
  choose()
  T.eq(asked, nil, 'one agent: no question')
  T.eq(got, 'claude', 'one agent: opens it')
  installed = {}
  local warned
  vim.notify = function(msg) warned = msg end
  choose()
  vim.notify = orig_notify
  T.eq(got, nil, 'nothing installed: nothing starts')
  assert(warned and warned:find('no agent CLI'), tostring(warned))
  -- starting a session remembers its agent; a resume doesn't
  agents.available, vim.ui.select = orig_avail, orig_select
  local sessions = require('up.sessions')
  fresh()
  sessions.new({ agent = 'claude', bin = 'true', args = {} })
  T.eq(agents.prefs().last, 'claude', 'last opened is remembered')
  agents.remember('codex')
  sessions.new({ agent = 'claude', bin = 'true', args = {}, resume = '00000000-0000-4000-8000-000000000000' })
  T.eq(agents.prefs().last, 'codex', 'a resume is not a choice')
  fresh()
  agents.remember(saved.last or 'claude')
  agents.set_ask(saved.ask ~= false)
end)

T.test('doctor: checks Neovim, built pieces, every agent, tools and the terminal; exits 0 when nothing blocks', function()
  local root = require('up').root
  local r = vim.system({ root .. '/bin/ultraprompt', 'doctor', '--no-keys' }, { text = true, env = { UP_NVIM = vim.v.progpath } }):wait(30000)
  local out = r.stdout or ''
  for _, section in ipairs({ 'Neovim', 'Built pieces', 'Agents', 'Tools', 'Terminal' }) do
    assert(out:find('\n' .. section, 1, true), 'section ' .. section .. ':\n' .. out)
  end
  -- every registered agent gets a line, installed or not
  for _, a in ipairs(require('up.agents').all()) do assert(out:find(a.label, 1, true), a.label .. ' listed') end
  assert(out:find('Alt key: not tested', 1, true), 'no keyboard: Alt test skipped')
  assert(not out:find('\27[', 1, true), 'no colors when not on a terminal')
  T.eq(r.code, 0, 'exit code (nothing blocking here)')
  T.note('%s', vim.trim(out:match('[^\n]+$') or ''))
end)

T.test('agents: another CLI plugs in through an adapter (command, env, hook shim, normalize)', function()
  local agents, sessions, stats = require('up.agents'), require('up.sessions'), require('up.stats')
  stats.setup()
  fresh()
  T.eq(agents.get().name, 'claude', 'Claude Code is the default')
  assert(agents.get('nope') == nil, 'unknown agent')
  -- a pretend CLI with its own hook vocabulary; its "hooks" run the shared
  -- shim, the way a CLI with command-only hooks would
  local telemetry = require('up.telemetry')
  local seen = {}
  agents.register({
    name = 'mock', label = 'Mock CLI', bin = 'sh',
    command = function(s)
      local shim = telemetry.hook_shim('mock')
      local a = vim.json.encode({ event = 'turn.begin', text = 'hi there' })
      local b = vim.json.encode({ event = 'tool.before', tool = 'shell', cmd = 'npm test', call = 'c1' })
      return { 'sh', '-c', 'printf %s "$1" | ' .. shim .. '; printf %s "$2" | ' .. shim .. '; echo HOOKED; exec cat', 'mock', a, b }
    end,
    env = function() return { MOCK_CLI = '1' } end,
    normalize = function(p)
      seen[#seen + 1] = p.event
      if p.event == 'turn.begin' then return { { kind = 'UserPromptSubmit', raw = { prompt = p.text } } } end
      if p.event == 'tool.before' then
        return { { kind = 'PreToolUse', raw = { tool_name = p.tool == 'shell' and 'Bash' or p.tool, tool_input = { command = p.cmd }, tool_use_id = p.call } } }
      end
      return {}
    end,
  })
  local s = sessions.new({ agent = 'mock', name = 'mocky' })
  T.eq(s.agent, 'mock', 'session knows its agent')
  T.wait(5000, function() return #seen == 2 end, 'both hooks arrived via the shim')
  local rec = stats.sessions[s.id]
  T.eq(rec.b.prompts, 1, 'normalized prompt counted on our session id')
  T.eq(rec.state, 'busy', 'busy after its pre-tool hook')
  T.eq(rec.tool and rec.tool.name, 'Bash', 'tool name mapped')
  T.eq(require('up.resume').find(s.id, 'mock'), nil, 'no store: nothing to resume')
  T.eq(#require('up.app').snapshot(), 0, 'not saved for a restart without a store')
  -- unknown agent: nothing starts
  local n = #sessions.list
  T.eq(sessions.new({ agent = 'nope' }), nil, 'unknown agent refused')
  T.eq(#sessions.list, n, 'no session added')
  fresh()
  agents.by_name.mock = nil
  agents.order = vim.tbl_filter(function(x) return x ~= 'mock' end, agents.order)
end)

T.test('telemetry: /resume and /clear inside Claude Code keep the card alive, on its new conversation', function()
  local sessions, stats, events, app, resume, telemetry =
    require('up.sessions'), require('up.stats'), require('up.events'), require('up.app'), require('up.resume'), require('up.telemetry')
  stats.setup()
  telemetry.start()
  fresh()
  -- Claude's settings send the card's id with hooks and the status line
  local st = vim.json.decode(require('up.agents.claude').settings('2.1.352'))
  local h = st.hooks.PreToolUse[1].hooks[1]
  T.eq(h.headers['x-up-session'], '$UP_SESSION', 'http hooks')
  assert(vim.tbl_contains(h.allowedEnvVars, 'UP_SESSION'), 'allowed to expand')
  assert(st.hooks.SessionStart[1].hooks[1].command:find('x-up-session: $UP_SESSION', 1, true), 'command hooks')
  assert(st.statusLine.command:find('x-up-session: $UP_SESSION', 1, true), 'status line')
  local s = sessions.new({ name = 'resumer', cmd = { 'sh', '-c', 'exec cat' } })
  local rec, old, new = stats.sessions[s.id], s.id, '99999999-8888-4777-8666-555555555555'
  -- through the real server, the way Claude posts them
  local server = require('up.server')
  local n = 0
  local count = events.on('*', function(e) if e.src == 'hook' or e.src == 'otel' then n = n + 1 end end)
  local function send(path, body, card)
    local want = n + 1
    T.sh(string.format([[curl -s -o /dev/null -H "x-up-token: $TOK" %s --data-binary @- %s <<'JSON'
%s
JSON]], card and ('-H "x-up-session: ' .. card .. '"') or '', server.url(path), vim.json.encode(body)), { TOK = server.token })
    T.wait(2000, function() return n >= want end, 'event in')
  end
  local function hook(kind, sid, p) send('/hook', vim.tbl_extend('force', { hook_event_name = kind, session_id = sid }, p or {}), old) end
  hook('SessionStart', old, { source = 'startup' })
  hook('SessionEnd', old, { reason = 'resume' })
  assert(rec.state ~= 'exited', 'still running: ' .. rec.state)
  hook('SessionStart', new, { source = 'resume' })
  hook('UserPromptSubmit', new, { prompt = 'carry on' })
  T.eq(rec.state, 'busy', 'hooks of the resumed conversation reach the card')
  T.eq(rec.b.prompts, 1, 'prompt counted on the card')
  T.eq(stats.sessions[new], nil, 'no ghost session')
  T.eq(s.native, new, 'knows its conversation')
  -- a late SessionEnd for the old one doesn't move it back
  hook('SessionEnd', old, { reason = 'resume' })
  T.eq(s.native, new, 'late SessionEnd')
  -- OpenTelemetry only carries Claude's id
  send('/v1/logs', { resourceLogs = { { resource = { attributes = {} }, scopeLogs = { { logRecords = { { attributes = {
    { key = 'event.name', value = { stringValue = 'api_request' } }, { key = 'session.id', value = { stringValue = new } },
    { key = 'cost_usd', value = { doubleValue = 0.5 } } } } } } } } } })
  T.eq(rec.b.cost, 0.5, 'cost lands on the card')
  -- a restart brings back the conversation it is on now
  local orig_find, orig_new = resume.find, sessions.new
  resume.find = function() return '/transcript' end
  s.agent = 'claude'
  local snap = app.snapshot()
  T.eq(snap[1].id, new, 'saved with the new id')
  T.eq(resume.open({ id = new, cwd = '/tmp' }), s, 'resuming the new one goes to this card')
  -- the conversation it left can be opened next to it, on a card of its own
  sessions.new = function(o) return orig_new({ resume = o.resume, name = o.name, cwd = o.cwd, cmd = { 'sh', '-c', 'exec cat' } }) end
  local s2 = resume.open({ id = old, cwd = '/tmp' })
  sessions.new, resume.find = orig_new, orig_find
  assert(s2 and s2 ~= s and s2.id ~= s.id, 'a second card')
  T.eq(s2.native, old, 'on the old conversation')
  -- the process really ending is what makes a card exited
  vim.fn.jobstop(s.job)
  T.wait(2000, function() return rec.state == 'exited' end, 'exited with its process')
  events.off('*', count)
  fresh()
end)

T.test('telemetry: OTLP logs and metrics are decoded (cumulative -> deltas)', function()
  local stats = require('up.stats')
  stats.setup()
  local s = stats.session('otel-1')
  local log = { resourceLogs = { { resource = { attributes = {} }, scopeLogs = { { logRecords = { {
    attributes = {
      { key = 'event.name', value = { stringValue = 'api_request' } },
      { key = 'session.id', value = { stringValue = 'otel-1' } },
      { key = 'cost_usd', value = { doubleValue = 0.0125 } },
      { key = 'input_tokens', value = { intValue = '1200' } },
      { key = 'output_tokens', value = { stringValue = '300' } },
      { key = 'cache_read_tokens', value = { intValue = '5000' } },
      { key = 'ttft_ms', value = { intValue = '850' } },
      { key = 'model', value = { stringValue = 'claude-haiku' } },
    } } } } } } } }
  T.eq(vim.trim(post('/v1/logs', vim.json.encode(log)).stdout), '200', 'logs status')
  T.wait(2000, function() return s.b.api == 1 end, 'api_request')
  T.eq(s.b.tok_in, 1200, 'input tokens'); T.eq(s.b.tok_out, 300, 'output tokens (string attr)')
  assert(math.abs(s.b.cost - 0.0125) < 1e-9, 'cost')
  local function metric(v)
    local point = { asDouble = v, attributes = { { key = 'type', value = { stringValue = 'added' } } } }
    local m = { name = 'claude_code.lines_of_code.count', sum = { aggregationTemporality = 2, isMonotonic = true, dataPoints = { point } } }
    local resource = { attributes = { { key = 'session.id', value = { stringValue = 'otel-1' } } } }
    return vim.json.encode({ resourceMetrics = { { resource = resource, scopeMetrics = { { metrics = { m } } } } } })
  end
  post('/v1/metrics', metric(10))
  post('/v1/metrics', metric(25))
  T.wait(2000, function() return s.b.loc_added == 25 end, 'cumulative -> 10 + 15')
end)


T.test('privacy: OTel identity and prompt/response text never reach the log', function()
  local events = require('up.events')
  local d = events.slim_otel({ ['user.email'] = 'someone@example.com', ['user.account_uuid'] = 'u', ['user.id'] = 'i',
    ['organization.id'] = 'o', ['anthropic.plan'] = 'p', prompt = 'secret prompt', response = 'secret reply',
    prompt_length = 13, cost_usd = 0.01, ['session.id'] = 's' })
  for _, k in ipairs({ 'user.email', 'user.account_uuid', 'user.id', 'organization.id', 'anthropic.plan', 'prompt', 'response' }) do
    T.eq(d[k], nil, k)
  end
  T.eq(d.cost_usd, 0.01, 'cost kept')
  T.eq(d.prompt_length, 13, 'length kept')
  T.eq(d['session.id'], 's', 'session kept')
end)

T.test('privacy: no prompt, reply, command, output, error or path reaches the log on disk', function()
  local events, stats = require('up.events'), require('up.stats')
  local sid = 'private-1'
  local function hook(kind, p)
    p.hook_event_name = kind; p.session_id = sid; p.cwd = '/Users/SECRET/project'; p.transcript_path = '/SECRET.jsonl'
    events.emit({ src = 'hook', sid = sid, kind = kind, d = events.slim_hook(p), raw = p })
  end
  local bash = { command = 'curl -H SECRET', description = 'SECRET' }
  hook('UserPromptSubmit', { prompt = 'SECRET' })
  hook('PreToolUse', { tool_name = 'Bash', tool_use_id = 'p1', tool_input = bash })
  hook('PostToolUse', { tool_name = 'Bash', tool_use_id = 'p1', tool_input = bash, tool_response = { stdout = 'SECRET', stderr = 'SECRET' } })
  hook('PreToolUse', { tool_name = 'Edit', tool_use_id = 'p2', tool_input = { file_path = '/x/SECRET.lua' } })
  hook('PostToolUseFailure', { tool_name = 'Edit', tool_use_id = 'p2', tool_input = { file_path = '/x/SECRET.lua' }, error = 'SECRET' })
  hook('PostToolBatch', { tool_calls = { { tool_name = 'Bash', tool_input = bash, tool_response = 'SECRET' } } })
  hook('Notification', { message = 'SECRET', title = 'SECRET', notification_type = 'idle_prompt' })
  hook('StopFailure', { error = 'SECRET', reason = 'SECRET with words' })
  hook('Stop', { last_assistant_message = 'SECRET' })
  hook('SomethingNew', { a_field_we_never_saw = 'SECRET', answers = { ['a SECRET question?'] = 'SECRET' } })
  events.emit({ src = 'otel', sid = sid, kind = 'tool_result', d = events.slim_otel({ tool_parameters = '{"command":"SECRET"}', error = 'SECRET', duration_ms = 12 }) })
  events.flush()
  local n, text = 0, {}
  for line in io.lines(string.format('%s/events-%s.jsonl', events.dir(), os.date('%Y-%m-%d'))) do
    if line:find('"private-1"', 1, true) then n = n + 1; text[n] = line end
  end
  local log = table.concat(text, '\n')
  assert(n >= 11, 'the events are logged: ' .. n)
  T.eq(log:match('[^\n]*SECRET[^\n]*'), nil, 'a line with private text')
  assert(log:find('"prompt_len":6', 1, true), 'prompt length kept')
  assert(log:find('"tool_name":"Bash"', 1, true), 'tool name kept')
  assert(log:find('"duration_ms":12', 1, true), 'numbers kept')
  -- handlers still see what they need
  T.eq(stats.sessions[sid].last.error, 'SECRET', 'the live card keeps the error')
end)

T.test('events: long text is clipped between characters, never through one', function()
  local d = require('up.events').slim_hook({ message = ('x'):rep(299) .. 'é' .. ('y'):rep(20) })
  T.eq(d.message, ('x'):rep(299) .. '…', 'the é that did not fit is left out whole')
end)

T.test('stats: an interrupt forgets the tool calls it cut off', function()
  local stats, events = require('up.stats'), require('up.events')
  local function hook(kind, p) events.emit({ src = 'hook', sid = 'cut-1', kind = kind, d = events.slim_hook(p), raw = p }) end
  hook('UserPromptSubmit', { prompt = 'go' })
  hook('PreToolUse', { tool_name = 'Bash', tool_use_id = 'c1', tool_input = { command = 'sleep 100' } })
  hook('Interrupt', {})
  T.eq(vim.tbl_count(stats.sessions['cut-1'].pending), 0, 'pending calls')
  T.eq(stats.sessions['cut-1'].state, 'idle', 'state')
end)

T.test('stats: a scripted turn adds up (tools, diff, failure, tests, wait, done)', function()
  local stats, events = require('up.stats'), require('up.events')
  local sid = 'stats-1'
  local today0 = stats.today().prompts
  local function hook(kind, p) p.hook_event_name = kind; p.session_id = sid; events.emit({ src = 'hook', sid = sid, kind = kind, d = events.slim_hook(p), raw = p }) end
  hook('UserPromptSubmit', { prompt = 'go' })
  local s = stats.sessions[sid]
  T.eq(s.state, 'busy', 'busy after prompt')
  hook('PreToolUse', { tool_name = 'Edit', tool_use_id = 't1', tool_input = { file_path = '/x/a.lua' } })
  T.eq(s.tool.name, 'Edit', 'current tool')
  T.sleep(30)
  hook('PostToolUse', { tool_name = 'Edit', tool_use_id = 't1', tool_input = { file_path = '/x/a.lua' },
    tool_response = { structuredPatch = { { lines = { ' a', '-b', '+c', '+d' } } } } })
  hook('PermissionRequest', { tool_name = 'Bash', tool_input = { command = 'npm test' } })
  T.eq(s.state, 'waiting', 'waiting on permission')
  T.sleep(50)
  hook('PreToolUse', { tool_name = 'Bash', tool_use_id = 't2', tool_input = { command = 'npm test' } })
  hook('PostToolUseFailure', { tool_name = 'Bash', tool_use_id = 't2', tool_input = { command = 'npm test' }, error = 'exit 1' })
  hook('Stop', {})
  T.eq(s.state, 'done', 'done')
  local b = s.b
  T.eq(b.prompts, 1, 'prompts'); T.eq(b.tools, 2, 'tools'); T.eq(b.tool_fail, 1, 'fails')
  T.eq(b.added, 2, 'added'); T.eq(b.removed, 1, 'removed'); T.eq(b.files, 1, 'files')
  T.eq(b.tests, 1, 'tests'); T.eq(b.tests_fail, 1, 'test fail'); T.eq(b.perm_asks, 1, 'asks')
  assert(b.perm_wait_ms >= 40, 'wait time ' .. b.perm_wait_ms)
  assert(b.by_tool.Edit.ms >= 25, 'edit duration')
  T.eq(stats.today().prompts, today0 + 1, 'today bucket')
  stats.save()
  local saved = vim.json.decode(io.open(events.dir() .. '/stats.json'):read('*a'))
  assert(saved.alltime.prompts >= 1, 'all-time persisted')
  events.flush()
  local log = io.open(string.format('%s/events-%s.jsonl', events.dir(), os.date('%Y-%m-%d'))):read('*a')
  assert(log:find('"stats%-1"'), 'events logged to disk')
  assert(not log:find('structuredPatch'), 'bulky tool output must not be logged')
end)

T.test('sidebar: subagents list under the card, collapsed until expanded; stops match by id, type or order', function()
  fresh()
  local sessions, events, sub, sidebar = require('up.sessions'), require('up.events'), require('up.subagents'), require('up.sidebar')
  sessions.open_sidebar()
  local s = sessions.new({ name = 'boss', cmd = { 'sh', '-c', 'exec cat' } })
  local function hook(kind, p) p = p or {}; p.hook_event_name = kind; p.session_id = s.id; events.emit({ src = 'hook', sid = s.id, kind = kind, d = events.slim_hook(p), raw = p }) end
  local function side() return table.concat(T.lines(sessions.side_buf), '\n') end
  hook('UserPromptSubmit', { prompt = 'look around' })
  -- the parent's Task call says what the subagent is for (Claude Code)
  hook('PreToolUse', { tool_name = 'Task', tool_use_id = 't1', tool_input = { description = 'map the codebase', subagent_type = 'Explore' } })
  hook('SubagentStart', { agent_id = 'a1', agent_type = 'Explore' })
  hook('SubagentStart', { agent_id = 'a2', agent_type = 'general-purpose' })
  hook('SubagentStart', { agent_type = 'Plan' }) -- no id (Cursor)
  -- tool calls inside a subagent carry its id
  hook('PreToolUse', { tool_name = 'Grep', agent_id = 'a1', tool_use_id = 'g1', tool_input = { pattern = 'TODO' } })
  hook('PostToolUse', { tool_name = 'Grep', agent_id = 'a1', tool_use_id = 'g1', tool_input = { pattern = 'TODO' } })
  T.eq(select(2, sub.counts(s.id)), 3, 'three running')
  T.wait(1000, function() return side():find('▸ ◆ 3 subagents · 3 running', 1, true) end, 'collapsed summary under the card')
  assert(not side():find('map the codebase', 1, true), 'rows hidden while collapsed')
  -- expand (Alt-e / click / Enter all toggle this)
  sub.toggle(s.id)
  T.wait(1000, function() return side():find('▾ ◆ 3 subagents', 1, true) and side():find('Explore · map the c', 1, true) end, 'expanded rows')
  assert(side():find('general-purpose', 1, true) and side():find('Plan', 1, true), side())
  T.eq(sub.of(s.id)[1].tools, 1, 'tool counted for its subagent')
  -- every line of the card and its list maps back to the session (click / Enter)
  local rows = T.lines(sessions.side_buf)
  local tree_row
  for i, l in ipairs(rows) do if l:find('Explore · map', 1, true) then tree_row = i end end
  T.eq(sidebar.sid_at(tree_row), s.id, 'a subagent row belongs to its session')
  T.eq(sidebar.sid_at(1), nil, 'the header belongs to nobody')
  -- stops: by id, then by type, then oldest running (Antigravity sends nothing)
  hook('SubagentStop', { agent_id = 'a2', agent_type = 'general-purpose' })
  T.eq(sub.of(s.id)[2].state, 'done', 'stopped by id')
  hook('SubagentStop', { agent_type = 'Plan' })
  T.eq(sub.of(s.id)[3].state, 'done', 'stopped by type')
  hook('SubagentStop', {})
  T.eq(sub.of(s.id)[1].state, 'done', 'stopped oldest running')
  T.wait(1000, function() return side():find('▾ ◆ 3 subagents', 1, true) and not side():find('running', 1, true) end, 'finished ones stay listed')
  -- collapse again, then a new prompt clears the finished ones (and the line)
  sub.toggle(s.id)
  T.wait(1000, function() return side():find('▸ ◆ 3 subagents', 1, true) end, 'collapsed again')
  hook('Stop', {})
  hook('UserPromptSubmit', { prompt = 'next' })
  T.eq(#sub.of(s.id), 0, 'new prompt clears finished subagents')
  T.wait(1000, function() return not side():find('subagent', 1, true) end, 'no list when there are none')
  hook('Stop', {})
  fresh()
end)

T.test('sidebar: live cards (busy spinner, NEEDS YOU, DONE) and finish alerts', function()
  fresh()
  local sessions, stats, events, banner = require('up.sessions'), require('up.stats'), require('up.events'), require('up.banner')
  sessions.open_sidebar()
  local a = sessions.new({ name = 'alpha', cmd = { 'sh', '-c', 'exec cat' } })
  local b = sessions.new({ name = 'beta', cmd = { 'sh', '-c', 'exec cat' } })
  local function hook(sid, kind, p) p = p or {}; p.hook_event_name = kind; p.session_id = sid; events.emit({ src = 'hook', sid = sid, kind = kind, d = events.slim_hook(p), raw = p }) end
  local function side() return table.concat(T.lines(sessions.side_buf), '\n') end
  hook(a.id, 'UserPromptSubmit', { prompt = 'x' })
  hook(a.id, 'PreToolUse', { tool_name = 'Bash', tool_use_id = 'q', tool_input = { command = 'make build' } })
  hook(b.id, 'UserPromptSubmit', { prompt = 'y' })
  hook(b.id, 'PermissionRequest', { tool_name = 'WebFetch', tool_input = {} })
  T.sleep(300)
  local txt = side()
  assert(txt:find('alpha') and txt:find('beta'), 'both cards')
  assert(txt:find('make build'), 'current tool on card')
  assert(txt:find('NEEDS YOU'), 'waiting card')
  assert(txt:find('wants WebFetch'), 'what it wants')
  local frame1 = txt
  T.sleep(300)
  assert(side() ~= frame1, 'cards animate while busy')
  -- beta is current; alpha finishing in the background must alert
  local made = {}
  local orig_toast = banner.toast
  banner.toast = function(text, o) made[#made + 1] = text; return orig_toast(text, o) end
  hook(a.id, 'PostToolUse', { tool_name = 'Bash', tool_use_id = 'q', tool_input = { command = 'make build' } })
  hook(a.id, 'Stop', {})
  -- beta is waiting, so the sidebar redraws on its 125ms animation tick rather
  -- than on every event: give DONE a frame or two to appear
  T.wait(1000, function() return side():find('DONE') end, 'done card')
  banner.toast = orig_toast
  local found = false
  for _, t in ipairs(made) do if t:find('alpha done') then found = true end end
  assert(found, 'done toast; toasts: ' .. table.concat(made, ' | '))
  for _, l in ipairs(T.lines(sessions.side_buf)) do T.out('       ' .. l) end
  sessions.switch(1)
  T.eq(stats.sessions[a.id].state, 'idle', 'viewing marks it seen')
  vim.cmd.stopinsert()
  sessions.close_all()
  sessions.list, sessions.cur, sessions.by_id = {}, 0, {}
end)


T.test('human: switching, typing, mashing, walking away and churn become events and effects', function()
  fresh()
  local human, game, events, sessions, stats, demo = require('up.human'), require('up.game'), require('up.events'), require('up.sessions'), require('up.stats'), require('up.demo')
  local seen, wpm = {}, nil
  local function spy(e) seen[e.kind] = (seen[e.kind] or 0) + 1; if e.kind == 'up.typing' then wpm = e.d.wpm end end
  local kinds = { 'up.switch', 'up.switch_frenzy', 'up.ping_pong', 'up.grand_tour', 'up.watched_pot', 'up.typing',
    'up.esc_spam', 'up.backspace', 'up.away', 'up.idle', 'up.churn' }
  for _, k in ipairs(kinds) do events.on(k, spy) end
  local before = vim.deepcopy(game.fired)
  sessions.open_sidebar()
  local a = demo.fake({ name = 'a' })
  demo.fake({ name = 'b' })
  demo.fake({ name = 'c' })
  -- switches made by code (demos, resume) are not yours
  sessions.switch(1)
  sessions.switch(2)
  T.sleep(50)
  T.eq(seen['up.switch'], nil, 'only your switches count')
  -- bounce between a (still working) and b with the real keys, then visit c
  -- (set before each switch: the fake agents report their own state as they start)
  for i = 1, 12 do
    if i % 2 == 1 then stats.set_state(stats.sessions[a.id], 'busy') end
    api.nvim_input(i % 2 == 1 and '<A-1>' or '<A-2>')
    T.sleep(40)
  end
  api.nvim_input('<A-3>')
  T.sleep(50)
  T.eq(seen['up.switch'], 13, 'every key switch counted')
  T.eq(seen['up.switch_frenzy'], 2, 'frenzy at 5 and 10')
  -- type a prompt into c like a person, then mash Esc and Backspace
  vim.cmd.startinsert()
  T.wait(1000, function() return api.nvim_get_mode().mode == 't' end, 'terminal mode')
  for ch in ('make the login page less ugly please'):gmatch('.') do api.nvim_input(ch); T.sleep(70) end
  api.nvim_input('<CR>')
  T.sleep(30)
  api.nvim_input('<Esc><Esc><Esc><Esc>')
  api.nvim_input(string.rep('<BS>', 20))
  T.sleep(50)
  vim.cmd.stopinsert()
  -- away while an agent finishes; idle while one works (thresholds shortened)
  local away_ms, idle_ms = human.AWAY_MS, human.IDLE_MS
  human.AWAY_MS, human.IDLE_MS = 0, 0
  human.focus(false)
  events.emit({ src = 'up', sid = a.id, kind = 'up.turn_done', d = {} })
  human.focus(true)
  stats.set_state(stats.sessions[a.id], 'busy')
  human.check_idle()
  human.AWAY_MS, human.IDLE_MS = away_ms, idle_ms
  -- opened and closed in a blink
  sessions.close(demo.fake({ name = 'oops' }), { force = true })
  T.sleep(300)
  for _, k in ipairs(kinds) do events.off(k, spy) end
  local missing = {}
  for _, k in ipairs(kinds) do if not seen[k] then missing[#missing + 1] = k end end
  assert(#missing == 0, 'no event: ' .. table.concat(missing, ', '))
  T.note('typed at %d WPM', wpm)
  assert(wpm >= 80 and wpm <= human.MAX_WPM, 'typing speed ' .. wpm)
  local new = {}
  for k, v in pairs(game.fired) do if v > (before[k] or 0) then new[#new + 1] = k end end
  table.sort(new)
  T.note('fired: %s', table.concat(new, ', '))
  for _, want in ipairs({ 'channel_surfing', 'switch_frenzy', 'ping_pong', 'grand_tour', 'watched_pot', 'esc_spam',
    'second_thoughts', 'back_at_desk', 'still_there', 'commitment_issues' }) do
    assert(game.fired[want] and game.fired[want] > (before[want] or 0), 'did not fire: ' .. want)
  end
  assert((game.fired.fast_fingers or 0) + (game.fired.keyboard_warrior or 0) > (before.fast_fingers or 0) + (before.keyboard_warrior or 0), 'typing speed effect')
  fresh()
  T.sleep(2500) -- let banners settle
end)


T.test('movers: the metric moving fastest is the one that flashes', function()
  fresh()
  local movers = require('up.movers')
  -- unit: tools tick along at their normal pace, then tokens burst
  local v = { tools = 0, tokens = 0, lines = 0 }
  local surges = 0
  for t = 1, 60 do
    v.tools = v.tools + (t % 3 == 0 and 1 or 0)
    v.lines = v.lines + 1
    movers.feed('unit', vim.deepcopy(v), t)
  end
  local quiet = movers.top('unit')
  assert(not quiet or quiet.key ~= 'tokens', 'nothing about tokens yet')
  for t = 61, 66 do
    v.tokens = v.tokens + 400000
    movers.feed('unit', vim.deepcopy(v), t)
  end
  local hot = movers.top('unit')
  T.eq(hot and hot.key, 'tokens', 'tokens burst is hottest')
  assert(hot.heat >= movers.SURGE, 'burst counts as a surge: ' .. hot.heat)
  T.note('top after burst: %s %s (%.1fx normal)', hot.label, hot.text, hot.heat)
  for t = 67, 100 do movers.feed('unit', vim.deepcopy(v), t) end
  local after = movers.top('unit')
  assert(not after or after.key ~= 'tokens', 'cools down when it stops')

  -- live: a fake agent's work makes something hot; it flashes on the dashboard and its card
  local demo, sessions, dash = require('up.demo'), require('up.sessions'), require('up.dashboard')
  sessions.open_sidebar()
  dash.open()
  local s = demo.fake({ name = 'hot', script = 'api', speed = 0.3 })
  T.wait(5000, function() return sessions.screen(s):find('fake agent') end, 'header')
  demo.type(s, 'go', nil, 5)
  local function flashing(buf)
    for _, m in ipairs(api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
      if (m[4].hl_group or ''):find('^UpHot') then return true end
    end
    for _, h in ipairs((require('up.paint').get(buf))) do
      if h[4]:find('^UpHot') then return true end
    end
  end
  T.wait(15000, function() return movers.top(s.id) and flashing(sessions.side_buf) end, 'hot number flashing on the card')
  T.wait(3000, function() return movers.top('today') and flashing(require('up.dashboard')._buf()) end, 'flashing on the dashboard')
  local top = movers.top('today')
  T.note('hottest overall: %s %s (%.1fx), on the card: %s', top.label, top.text, top.heat, movers.top(s.id).label)
  -- the leader can change between reads: the header must name whichever is hottest now
  T.wait(3000, function()
    local now = movers.top('today')
    return now and table.concat(T.lines(sessions.side_buf), '\n'):find('▲ ' .. now.label, 1, true)
  end, 'sidebar header names it')
  T.wait(15000, function() return require('up.stats').sessions[s.id].b.turns == 1 end, 'turn done')
  dash.close()
  sessions.close_all()
  sessions.list, sessions.cur, sessions.by_id = {}, 0, {}
end)

T.test('dashboard: renders now / today / tools / sparklines / all time', function()
  local dash = require('up.dashboard')
  local text = table.concat(dash.lines(), '\n')
  for _, want in ipairs({ 'today', 'tools today', 'last 30 minutes', 'all time', 'cache hit', 'Edit' }) do
    assert(text:find(want, 1, true), 'missing ' .. want)
  end
  dash.open()
  T.sleep(1200)
  assert(dash.is_open(), 'opened')
  dash.close()
end)

T.test('sessions: terminal buffers, sidebar, switching with keys', function()
  fresh()
  local sessions = require('up.sessions')
  sessions.open_sidebar()
  local a = sessions.new({ name = 'alpha', cmd = { 'sh', '-c', 'echo READY-A; exec cat' } })
  local b = sessions.new({ name = 'beta', cmd = { 'sh', '-c', 'echo READY-B; exec cat' } })
  T.wait(2000, function() return sessions.screen(a):find('READY%-A') and sessions.screen(b):find('READY%-B') end, 'both terminals')
  T.eq(api.nvim_win_get_buf(sessions.main_win()), b.buf, 'newest is shown')
  api.nvim_set_current_win(sessions.main_win())
  api.nvim_feedkeys(api.nvim_replace_termcodes('<A-j>', true, false, true), 'mx', false)
  T.eq(api.nvim_win_get_buf(sessions.main_win()), a.buf, '<A-j> switches')
  sessions.send_keys(a, 'typed into alpha<CR>')
  T.wait(2000, function() return sessions.screen(a):find('typed into alpha') end, 'echo from cat')
  local side = table.concat(T.lines(sessions.side_buf), '\n')
  assert(side:find('alpha') and side:find('beta'), 'sidebar lists sessions')
    vim.cmd.stopinsert()
  sessions.close_all()
  sessions.list, sessions.cur = {}, 0
end)


T.test('sessions: Alt-x closes the current one (asks first while it works), card and process gone', function()
  local sessions, stats = require('up.sessions'), require('up.stats')
  fresh()
  sessions.open_sidebar()
  local a = sessions.new({ name = 'keep-me', cmd = { 'sh', '-c', 'exec cat' } })
  local b = sessions.new({ name = 'close-me', cmd = { 'sh', '-c', 'exec cat' } })
  local pid = vim.fn.jobpid(b.job)
  stats.set_state(stats.session(b.id), 'busy')
  T.eq(sessions.close(), false, 'busy: asks first')
  T.eq(#sessions.list, 2, 'still there')
  T.eq(sessions.close(), true, 'second press closes')
  T.eq(#sessions.list, 1, 'one left')
  T.eq(sessions.current(), a, 'switched to the neighbor')
  T.eq(api.nvim_win_get_buf(sessions.main_win()), a.buf, 'neighbor shown')
  assert(not api.nvim_buf_is_valid(b.buf), 'buffer gone')
  T.wait(3000, function() return not require('up.reaper').alive(pid) end, 'process ended')
  local side = table.concat(T.lines(sessions.side_buf), '\n')
  assert(side:find('keep%-me') and not side:find('close%-me'), 'card gone')
  -- an idle one closes straight away; the last one leaves an empty window
  T.eq(sessions.close(), true, 'idle closes at once')
  T.eq(#sessions.list, 0, 'none left')
  vim.cmd.stopinsert()
  fresh()
end)

T.test('keys: Shift-Enter reaches a program as a distinct key (kitty protocol)', function()
  fresh()
  local sessions = require('up.sessions')
  -- program asks for kitty keyboard flags, then prints every byte it gets as hex
  local prog = [[printf '\033[>1u'; stty raw -echo; while true; do dd bs=1 count=1 2>/dev/null | od -An -tx1; done]]
  local s = sessions.new({ name = 'keys', cmd = { 'sh', '-c', prog } })
  T.sleep(300)
  sessions.send_keys(s, '<S-CR>')
  T.wait(2000, function() return sessions.screen(s):find('1b') ~= nil end, 'bytes')
  T.sleep(200)
  local hex = sessions.screen(s):gsub('%s+', ' ')
  T.note('<S-CR> arrived as: %s', hex)
  assert(hex:find('1b 5b 31 33 3b 32 75'), 'expected ESC [ 13 ; 2 u')
  vim.cmd.stopinsert()
  sessions.close_all()
end)


T.test('reaper: survivors are ended after Neovim is killed with kill -9', function()
  local root = require('up').root
  local state = vim.fn.tempname()
  local n = math.random(100000, 999999)
  -- a second Neovim runs a child that ignores HUP and TERM, then gets kill -9
  local child = string.format("trap '' HUP TERM; exec sleep %d", n)
  local lua = string.format('require("up.reaper").setup(); vim.cmd("enew"); vim.fn.jobstart({"sh", "-c", %q}, { term = true })', child)
  local nv = vim.system({ 'nvim', '--headless', '--clean', '--cmd', 'set rtp^=' .. root, '-c', 'lua ' .. lua },
    { env = { XDG_STATE_HOME = state, NVIM_APPNAME = 'up-reaper' } })
  local rec = state .. '/up-reaper/procs/' .. nv.pid .. '.procs'
  local function running() return vim.system({ 'pgrep', '-f', 'sleep ' .. n }):wait().code == 0 end
  T.wait(5000, function()
    local f = io.open(rec)
    local txt = f and f:read('*a') or ''
    if f then f:close() end
    return running() and select(2, txt:gsub('\n', '')) >= 2
  end, 'watchdog record')
  uv.kill(nv.pid, 'sigkill')
  T.sleep(500)
  assert(running(), 'child should outlive kill -9 on its own (it ignores HUP)')
  local t0 = uv.now()
  T.wait(8000, function() return not running() end, 'watchdog to end the child')
  T.note('child ended %.1fs after kill -9 (TERM ignored, so KILL after 2s)', (uv.now() - t0) / 1000)
  T.wait(2000, function() return not uv.fs_stat(rec) end, 'record removed') -- right after the kill
end)

T.test('reaper: startup sweep ends processes recorded by a dead instance', function()
  local reaper = require('up.reaper')
  local n = math.random(100000, 999999)
  local job = vim.fn.jobstart({ 'sh', '-c', string.format("trap '' HUP TERM; exec sleep %d", n) }, { detach = true })
  local pid = vim.fn.jobpid(job)
  T.sleep(200)
  local start = vim.trim(vim.system({ 'ps', '-o', 'lstart=', '-p', tostring(pid) }):wait().stdout):gsub('%s+', ' ')
  local dead = 99999
  while reaper.alive(dead) do dead = dead - 1 end
  local path = reaper.dir() .. '/' .. dead .. '.procs'
  local f = assert(io.open(path, 'w'))
  f:write(string.format('watchdog %d\n%d|%s\n', dead, pid, start))
  f:close()
  local ended
  reaper.sweep(function(count) ended = count end)
  T.wait(8000, function() return ended ~= nil end, 'sweep')
  T.eq(ended, 1, 'processes ended')
  assert(not reaper.alive(pid), 'process gone')
  assert(not uv.fs_stat(path), 'record removed')
end)

T.test('fake agent: a scripted turn goes through the real telemetry pipeline', function()
  fresh()
  local demo, sessions, stats = require('up.demo'), require('up.sessions'), require('up.stats')
  sessions.open_sidebar()
  local s = demo.fake({ name = 'fake-infra', script = 'infra', speed = 0.05 })
  T.wait(5000, function() return sessions.screen(s):find('fake agent') end, 'header')
  T.wait(5000, function() return stats.sessions[s.id].ctx end, 'status line posted')
  demo.type(s, 'bump it', nil, 5)
  T.wait(8000, function() return stats.sessions[s.id].state == 'waiting' end, 'permission prompt (NEEDS YOU)')
  vim.fn.chansend(s.job, '1\r')
  T.wait(8000, function() return stats.sessions[s.id].b.turns == 1 end, 'Stop')
  T.sleep(300)
  local b = stats.sessions[s.id].b
  T.eq(b.prompts, 1, 'prompts')
  T.eq(b.tools, 4, 'tools (Read, Edit, Bash, Bash)')
  T.eq(b.added .. '/' .. b.removed, '6/2', 'diff from hooks')
  T.eq(b.loc_added, 6, 'lines from the OTLP metric')
  T.eq(b.perm_asks, 1, 'permission asks')
  T.eq(b.api, 3, 'api requests (OTLP logs)')
  assert(b.cost > 0, 'cost')
  assert(sessions.screen(s):find('Apply complete'), 'transcript')
  T.note('%d tools, +%d -%d, %d api, $%.3f, waited %.1fs', b.tools, b.added, b.removed, b.api, b.cost, b.perm_wait_ms / 1000)
  sessions.close_all()
  sessions.list, sessions.cur, sessions.by_id = {}, 0, {}
end)

T.test('demo: fake agents, alerts, banners, DAEMON, wingman, donut, dashboard, start to finish', function()
  fresh()
  local demo, stats = require('up.demo'), require('up.stats')
  local head, wingman, banner, programs = require('up.head'), require('up.wingman'), require('up.banner'), require('up.programs')
  local psychic, game = require('up.psychic'), require('up.game')
  local fired = vim.deepcopy(game.fired)
  local seen = { daemon = {}, banners = {}, toasts = {}, rolls = 0, donuts = 0, psychic = {} }
  local orig_hands = psychic.hands
  psychic.hands = function(o) local s = orig_hands(o); seen.psychic[#seen.psychic + 1] = s; return s end
  local orig = { speak = head.speak, roll = wingman.roll, show = banner.show, toast = banner.toast, donut = programs.donut }
  head.speak = function(t, o) table.insert(seen.daemon, t); return orig.speak(t, o) end
  seen.roll_lines = {}
  wingman.roll = function(o) seen.rolls = seen.rolls + 1; table.insert(seen.roll_lines, o and o.line); return orig.roll(o) end
  banner.show = function(t, o) table.insert(seen.banners, t); return orig.show(t, o) end
  banner.toast = function(t, o) table.insert(seen.toasts, t); return orig.toast(t, o) end
  programs.donut = function(o) seen.donuts = seen.donuts + 1; return orig.donut(o) end
  local t0 = uv.now()
  local r = demo.run({ speed = 0.1 })
  local ok, err = pcall(T.wait, 180000, function() return demo.running() == nil end, 'demo to finish')
  for k, fn in pairs({ speak = head, roll = wingman, show = banner, toast = banner, donut = programs }) do fn[k] = orig[k] end
  psychic.hands = orig_hands
  assert(ok, err)
  T.note('ran %.0fs; banners: %s', (uv.now() - t0) / 1000, table.concat(seen.banners, ', '))
  T.eq(#seen.psychic, 1, 'the psychic moved the sessions')
  assert((game.fired.prophecy_fulfilled or 0) > (fired.prophecy_fulfilled or 0), 'the prophecy came true')
  T.note('toasts: %s', table.concat(seen.toasts, ' | '))
  T.eq(#seen.daemon, 3, 'DAEMON speeches (intro, permission, finale)')
  assert(seen.daemon[2]:find('terraform apply'), 'DAEMON names the command: ' .. seen.daemon[2])
  assert(vim.tbl_contains(seen.roll_lines, 'THREE FOR THREE, ROOKIE!'), 'the finale wingman roll')
  T.eq(seen.donuts, 1, 'donut')
  local all = table.concat(seen.banners, '\n') .. '\n' .. table.concat(seen.toasts, '\n')
  for _, want in ipairs({ 'ULTRAPROMPT', 'GREEN', 'KILL STREAK', 'JACKPOT', 'PROPHECY FULFILLED', 'BIG EDIT', 'COMBO ×3', 'needs you', 'approved infra', 'tests failed', 'demo over' }) do
    assert(all:find(want, 1, true), 'missing ' .. want)
  end
  -- each agent finished its job ('ship it', the prophecy, is a second turn for the first)
  for _, s in ipairs(r.sessions) do assert(stats.sessions[s.id].b.turns >= 1, s.name .. ' finished') end
  assert(require('up.dashboard').is_open(), 'dashboard open at the end')
  require('up.dashboard').close()
  require('up.sessions').close_all()
end)


T.test('tour: every feature once, each checked off as it happens; none fails', function()
  fresh()
  fresh_day()
  local tour, windows = require('up.tour'), require('up.windows')
  local res
  local t0 = uv.now()
  tour.run({ speed = 0.2, on_done = function(r) res = r end })
  local ok, err = pcall(T.wait, 420000, function() return res ~= nil end, 'the tour to finish')
  if not ok then tour.stop() end
  local bad = {}
  for i, s in ipairs(res or tour.results() or {}) do
    if s.state ~= 'pass' then
      bad[#bad + 1] = string.format('%d %s: %s %s', i, s.title, s.state, s.why or '')
    end
  end
  T.note('ran %.0fs, %d steps', (uv.now() - t0) / 1000, #(res or tour.results() or {}))
  for _, b in ipairs(bad) do T.note('%s', b) end
  -- the list followed into the other window and stays up afterwards
  tour.close_list()
  require('up.dashboard').close()
  while #windows.list > 1 do windows.switch(#windows.list); windows.close() end
  require('up.sessions').close_all()
  assert(ok, err)
  for _, b in ipairs(bad) do
    assert(b:find(': skip muted', 1, true), 'not every step passed:\n' .. table.concat(bad, '\n'))
  end
end)

T.test('demo 2 (chaos mode): every remaining effect fires', function()
  fresh()
  fresh_day()
  local demo, game, stats = require('up.demo'), require('up.game'), require('up.stats')
  local slots = require('up.slots')
  local before = vim.deepcopy(game.fired)
  local pulls = {}
  local orig_pull = slots.pull
  slots.pull = function(o)
    local st = orig_pull(o)
    if st then pulls[#pulls + 1] = o and o.outcome or 'random' end -- busy machine: the demo retries
    return st
  end
  local best = require('up.combo').records().best_score
  local t0 = uv.now()
  local unlocked = 0
  local function count_ach() unlocked = unlocked + 1 end
  require('up.events').on('up.achievement', count_ach)
  local psychic = require('up.psychic')
  local acts, orig_black, orig_read = {}, psychic.blackout, psychic.read
  psychic.blackout = function(o) acts[#acts + 1] = 'blackout'; return orig_black(o) end
  psychic.read = function(o)
    acts.behavior = psychic.behavior() -- what it saw during the demo
    local s = orig_read(o)
    acts[#acts + 1] = 'read'
    acts.said = s.said
    return s
  end
  local r = demo.run({ which = 2, speed = 0.5 })
  local ok, err = pcall(T.wait, 180000, function() return demo.running() == nil end, 'demo 2 to finish')
  psychic.blackout, psychic.read = orig_black, orig_read
  slots.pull = orig_pull
  require('up.events').off('up.achievement', count_ach)
  assert(ok, err)
  local new = {}
  for k, v in pairs(game.fired) do if v > (before[k] or 0) then new[#new + 1] = k end end
  table.sort(new)
  T.note('ran %.0fs; fired: %s', (uv.now() - t0) / 1000, table.concat(new, ', '))
  local want = { 'level_up', 'promoted', 'combo_3', 'combo_5', 'combo_8', 'combo_13', 'high_score', 'lazy_prompt', 'rage_prompt', 'polite', 'essay',
    'first_try', 'flawless', 'commit', 'push', 'pr_opened', 'new_file',
    'tilt', 'danger_command', 'huge_edit', 'monster_diff', 'demolition', 'big_turn', 'research_mode',
    'going_online', 'plan_ready', 'swarm', 'ctx_50', 'ctx_75', 'ctx_90', 'memory_wipe', 'interrupted', 'speedrun', 'triple_kill' }
  local missing = {}
  for _, k in ipairs(want) do if not (game.fired[k] and game.fired[k] > (before[k] or 0)) then missing[#missing + 1] = k end end
  local spend, tokens = false, false
  for _, k in ipairs(new) do
    if k:find('^spend_') then spend = true end
    if k:find('^tokens_') then tokens = true end
  end
  if not spend then missing[#missing + 1] = 'spend milestone' end
  if not tokens then missing[#missing + 1] = 'token milestone' end
  assert(#missing == 0, 'did not fire: ' .. table.concat(missing, ', '))
  T.eq(table.concat(pulls, ','), 'triple,pair', 'slot pulls')
  T.eq(table.concat(acts, ','), 'blackout,read', 'the psychic: fake quit after the rage prompt, a reading at the end')
  T.note('the reading: %s', table.concat(acts.said or {}, ' | '))
  local saw = table.concat(acts.behavior, '\n')
  assert(saw:find('getting shorter', 1, true) and saw:find('shouted at your agents once', 1, true), 'watched the demo prompts:\n' .. saw)
  for k = 2, math.min(1 + #acts.behavior, #acts.said - 1) do
    assert(vim.tbl_contains(acts.behavior, acts.said[k]), 'not about the demo: ' .. acts.said[k])
  end
  T.note('achievements unlocked in demo 2: %d', unlocked)
  assert(unlocked >= 20, 'demo 2 unlocks plenty of achievements: ' .. unlocked)
  T.eq(require('up.combo').records().best_score, best, 'demo scoreboard is a sandbox')
  for _, s in ipairs(r.sessions) do assert(stats.sessions[s.id].b.turns >= 3, s.name .. ' worked') end
  require('up.dashboard').close()
  require('up.sessions').close_all()
end)

end)
