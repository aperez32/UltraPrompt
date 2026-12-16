-- Proof-of-concept checks for each effect, no Claude needed.
-- Run: poc/tests/run features
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h') .. '/lib.lua')
local api = vim.api
local uv = vim.uv
vim.o.columns, vim.o.lines = 140, 45
local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, 'p')

local sound = require('up.sound')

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

T.test('sound: afplay plays an effect without blocking the editor', function()
  local code, ms
  local t0 = uv.hrtime()
  assert(sound.play('blip', { force = true, volume = 0, on_exit = function(c, m) code, ms = c, m end }), 'spawn failed')
  local returned = (uv.hrtime() - t0) / 1e6
  T.wait(3000, function() return code ~= nil end, 'afplay exit')
  T.eq(code, 0, 'afplay exit code')
  T.note('play() returned in %.1fms; afplay ran %.0fms for a 60ms blip', returned, ms)
  assert(returned < 20, 'play() blocked')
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

T.test('banner: big text float slams in, shakes, cycles color, closes', function()
  local b = require('up.banner').show('KILL STREAK', { sub = 'x3 MULTIPLIER', ms = 700 })
  local text = table.concat(T.lines(b.buf), '\n')
  assert(text:find('█'), 'no block letters')
  assert(text:find('x3 MULTIPLIER'), 'no subtitle')
  local cols, borders = {}, {}
  T.wait(500, function()
    if not api.nvim_win_is_valid(b.win) then return false end
    cols[api.nvim_win_get_config(b.win).col] = true
    borders[vim.wo[b.win].winhighlight] = true
    return b.frames >= 8
  end, 'frames')
  assert(vim.tbl_count(cols) > 1, 'did not shake')
  assert(vim.tbl_count(borders) > 3, 'border color did not cycle')
  T.wait(1000, function() return not api.nvim_win_is_valid(b.win) end, 'banner close')
  T.note('%d frames, %d positions, %d border colors', b.frames, vim.tbl_count(cols), vim.tbl_count(borders))
  for i, l in ipairs(require('up.font').render('KILL STREAK')) do T.out('       ' .. l) if i == 5 then break end end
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
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(s.buf, -1, 0, -1, { details = true })) do
      if (m[4].hl_group or ''):find('UpGlow[345]') then rows[m[2]] = true end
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

T.test('telemetry: hook JSON over the socket (nc), and a status line reply', function()
  local tel = require('up.telemetry')
  local sock = tel.start()
  local got
  tel.on('UserPromptSubmit', function(msg) got = msg end)
  tel.handlers.StatusLine = nil
  tel.on('StatusLine', function(msg) if msg.model then return 'STATUS:' .. msg.model.display_name end end)
  local payload = vim.json.encode({ hook_event_name = 'UserPromptSubmit', session_id = 'x', prompt = 'hello' })
  local t0 = uv.hrtime()
  T.sh([[printf '%s' "$P" | nc -U -w 3 "$UP_SOCK"]], { P = payload, UP_SOCK = sock })
  T.wait(3000, function() return got ~= nil end, 'hook delivery')
  T.eq(got.prompt, 'hello', 'prompt')
  T.note('hook delivered in %.1fms (includes spawning sh + nc)', (uv.hrtime() - t0) / 1e6)
  local status = vim.json.encode({ model = { display_name = 'Haiku' }, cost = { total_cost_usd = 0.01 } })
  local r = T.sh([[printf '%s' "$P" | nc -U -w 3 "$UP_SOCK"]], { P = status, UP_SOCK = sock })
  T.eq(r.stdout, 'STATUS:Haiku', 'status reply')
  local s = vim.json.decode(tel.settings())
  T.eq(#vim.tbl_keys(s.hooks), #tel.EVENTS, 'hook events in --settings')
end)

T.test('sessions: terminal buffers, sidebar, switching with keys', function()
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
  for _, l in ipairs(T.lines(sessions.side_buf)) do T.out('       │' .. l) end
  vim.cmd.stopinsert()
  sessions.close_all()
  sessions.list, sessions.cur = {}, 0
end)

T.test('keys: Shift-Enter reaches a program as a distinct key (kitty protocol)', function()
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

end)
