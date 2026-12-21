-- THE GREAT GREPPO: an original fourth-wall psychic. A levitating brain
-- (tools/make_brain.py, rendered donut-style by 3d-ascii-viewer) with psychic
-- ripples rolling off it, who "reads your mind" and plays tricks on the app.
--
--   read      cold reading, only from what ULTRAPROMPT itself already knows:
--             the folder you launched it in, the sessions open here, its own
--             stats, your level, an achievement you don't have yet, the hour,
--             how fast you type
--   hands     "take your hands off the keyboard": touch a key and it knows
--             (it lets the key through); keep still and your sessions switch by
--             themselves, then settle back where you were
--   blackout  the app seems to quit to your shell prompt. It didn't.
--   prophecy  names the first word of your next prompt (your most common
--             first word); the next prompt you send fulfils it or not
--
-- It never reads anything outside ULTRAPROMPT's own data and the folder it
-- runs in (no other projects, no Claude transcripts, no shell history).
-- Nothing leaves the machine and nothing new is stored: prompt first words
-- are counted in memory only. Speech is macOS `say`.

local util = require('up.util')
local sound = require('up.sound')
local model3d = require('up.model3d')
local anim = require('up.anim')
local api = vim.api
local uv = vim.uv
local M = {}

M.NAME = 'THE GREAT GREPPO'
M.VOICE = 'Whisper'
M.RATE = 165

local W, H, CAP = 92, 30, 3 -- resized to the screen in perform()
local ZOOM = 104
local LIGHT = '0.3,-1,-0.5'

local PAL = {
  bg = '#06020a',
  brain = { '#1a0a22', '#26102f', '#34163f', '#451c52', '#5a2268', '#722a7f', '#8c3497', '#a742ad',
    '#c257c0', '#da78d0', '#ef9fe0', '#ffd6f4' },
  ripple = { '#1c0f2e', '#3a1f63', '#6a3fb0', '#a77bff', '#e2ccff' }, -- far .. near
  spark = '#ffffff',
  text = '#e9cfff',
  title = '#ff8ad8',
  border = '#3a1f63',
}

util.highlights(function(set)
  local bg = PAL.bg
  for i, c in ipairs(PAL.brain) do set('UpPsyBrain' .. i, { fg = c, bg = bg }) end
  for i, c in ipairs(PAL.ripple) do set('UpPsyRipple' .. i, { fg = c, bg = bg, bold = i >= 4 }) end
  set('UpPsySpark', { fg = PAL.spark, bg = bg, bold = true })
  set('UpPsyBg', { fg = PAL.brain[6], bg = bg })
  set('UpPsyText', { fg = PAL.text, bg = bg, italic = true })
  set('UpPsyBorder', { fg = PAL.border, bg = bg })
  set('UpPsyTitle', { fg = PAL.title, bg = bg, bold = true })
  -- the fake shell: the terminal's own default colors (no fg/bg), like a real prompt
  set('UpPsyBlack', {})
end)

local LUM = {}
for i = 1, #model3d.CHARS do LUM[model3d.CHARS:sub(i, i)] = i end
local RING = { 'o', 'o', '∘', '·', '·' } -- near .. far

local state = nil
function M.is_open() return state ~= nil end

-- ---- the stage ----------------------------------------------------------------------------

local function compose(s, lines, now)
  local t = (now - s.t0) / 1000
  local bob = math.floor(1.3 * math.sin(t * 1.6) + 0.5) -- levitating
  local grid, hls = {}, {}
  local total = H + CAP
  for r = 1, total do
    grid[r], hls[r] = {}, {}
    for c = 1, W do grid[r][c], hls[r][c] = ' ', nil end
  end
  local cx, cy = W / 2, H / 2 + bob

  -- ripples: rings roll outward from the brain, faster and more often while it speaks
  if now - (s.last_ring or 0) > (s.speaking and 380 or 950) then
    s.rings[#s.rings + 1] = { t = now }
    s.last_ring = now
  end
  local maxr = W / 2 + 2
  for i = #s.rings, 1, -1 do
    local rad = W * 0.22 + (now - s.rings[i].t) / 1000 * (s.speaking and 17 or 11)
    if rad > maxr then
      table.remove(s.rings, i)
    else
      local lv = math.max(1, math.min(5, 5 - math.floor(rad / maxr * 5)))
      local steps = math.floor(rad * 7)
      for k = 0, steps - 1 do
        local a = k / steps * 2 * math.pi
        local c = math.floor(cx + rad * math.cos(a) + 0.5)
        local r = math.floor(cy + rad * math.sin(a) / 2.1 + 0.5)
        if r >= 1 and r <= H and c >= 1 and c <= W then grid[r][c], hls[r][c] = RING[6 - lv], 'UpPsyRipple' .. lv end
      end
    end
  end

  -- the brain, bobbing; while it speaks it pulses brighter and neurons fire
  local boost = s.speaking and (math.sin(t * 11) > 0.3 and 1 or 0) or 0
  for r = 1, H do
    local l = lines[r - bob] or ''
    for c = 1, math.min(W, #l) do
      local ch = l:sub(c, c)
      if LUM[ch] then
        local lv = math.min(12, LUM[ch] + boost)
        if s.speaking and math.random() < 0.012 then
          grid[r][c], hls[r][c] = '*', 'UpPsySpark'
        else
          grid[r][c], hls[r][c] = model3d.CHARS:sub(lv, lv), 'UpPsyBrain' .. lv
        end
      end
    end
  end

  -- caption, typewriter while speaking
  local chars = s.speaking and math.floor((now - s.cap_t0) / 55) or math.huge
  local shown = 0
  for i, cap in ipairs(s.caption) do
    if i > CAP then break end
    local take = math.max(0, math.min(#cap, chars - shown))
    shown = shown + take
    local text = ' ' .. cap:sub(1, take)
    for c = 1, W do grid[H + i][c] = text:sub(c, c) ~= '' and text:sub(c, c) or ' '; hls[H + i][c] = 'UpPsyText' end
  end

  local out, marks = {}, {}
  for r = 1, total do
    local parts, byte, run_hl, run_start = {}, 0, nil, 0
    for c = 1, W do
      local hl = hls[r][c]
      if hl ~= run_hl then
        if run_hl then marks[#marks + 1] = { r - 1, run_start, byte, run_hl } end
        run_hl, run_start = hl, byte
      end
      parts[c] = grid[r][c]
      byte = byte + #grid[r][c]
    end
    if run_hl then marks[#marks + 1] = { r - 1, run_start, byte, run_hl } end
    out[r] = table.concat(parts)
  end
  return out, marks
end

local wrap = util.wrap

local function say(s, text, done)
  s.caption, s.cap_t0, s.speaking = wrap(text, W - 2), uv.now(), true
  s.said[#s.said + 1] = text
  sound.say(text, {
    voice = M.VOICE, rate = M.RATE, out = s.out and (s.out .. #s.said .. '.aiff') or nil,
    priority = 2, -- a character on stage: the wingman waits for it (sound.say ranks)
    on_exit = function()
      if state ~= s then return end
      s.speaking = false
      anim.after(450, done)
    end,
  })
end

-- Run a script on the stage. Each step is a line to speak, or an action
-- function(next, s) that calls next() when it is done.
-- opts: { out (render speech to files with this prefix), on_done }
function M.perform(steps, opts)
  opts = opts or {}
  M.close()
  W = math.min(92, vim.o.columns - 4)
  H = math.min(30, vim.o.lines - CAP - 6)
  local s = { t0 = uv.now(), cap_t0 = uv.now(), caption = {}, rings = {}, said = {}, frames = 0, out = opts.out,
    side = math.random() < 0.5 and 90 or 270 }
  state = s
  s.view = model3d.window({
    obj = model3d.models() .. '/brain.obj', w = W, h = H, win_h = H + CAP, zoom = ZOOM, ms = 70, light = LIGHT, step = 4,
    row = math.max(0, math.floor((vim.o.lines - H - CAP) / 2) - 2), col = math.floor((vim.o.columns - W) / 2) - 1, zindex = 200,
    border = 'rounded', title = ' ' .. M.NAME .. ' ', hl = 'NormalFloat:UpPsyBg,FloatBorder:UpPsyBorder,FloatTitle:UpPsyTitle',
    pose = function(t)
      if s.done_at and uv.now() - s.done_at > 1500 then return false end
      -- mostly in profile (the shape everyone knows), turning to show a little of the top
      return { az = s.side + 38 * math.sin(t * 0.55), alt = 14 + 8 * math.sin(t * 0.4) }
    end,
    on_frame = function(lines)
      local out, marks = compose(s, lines, uv.now())
      s.frames = s.frames + 1
      if s.buf then require('up.paint').set(s.buf, marks) end
      return out
    end,
    on_close = function() if state == s then state = nil end end,
  })
  s.buf, s.win = s.view.buf, s.view.win

  local i = 0
  local function step()
    if state ~= s then return end
    i = i + 1
    local st = steps[i]
    if st == nil then
      s.done_at = uv.now()
      if opts.on_done then opts.on_done(s) end
    elseif type(st) == 'string' then
      say(s, st, step)
    else
      st(step, s)
    end
  end
  step()
  return s
end

function M.close()
  local s = state
  if not s then return end
  state = nil
  if s.keys_off then s.keys_off() end
  sound.stop_speech()
  if s.view then s.view.close() end
  if s.dismiss then s.dismiss() end
end

-- Watch the keyboard for `ms`. cb(touched) as soon as a key is typed, or at
-- the end. With `swallow` the key is eaten (during the fake quit, so nothing
-- typed at the "shell" lands in an agent); otherwise it goes through, so an
-- Esc meant for an agent still reaches it.
local KEYS = api.nvim_create_namespace('up.psychic.keys')
local function watch_keys(s, ms, cb, swallow)
  local finished = false
  local function finish(touched)
    if finished then return end
    finished = true
    vim.on_key(nil, KEYS)
    s.keys_off = nil
    cb(touched)
  end
  s.keys_off = function() finished = true; vim.on_key(nil, KEYS) end
  vim.on_key(function(_, typed)
    if typed and typed ~= '' then
      vim.schedule(function() finish(true) end)
      if swallow then return '' end
    end
  end, KEYS)
  anim.after(ms, function() if state == s then finish(false) end end)
end
M._watch_keys = watch_keys

-- ---- what it "knows" ---------------------------------------------------------------------

local commas = util.commas
local pick = util.pick
-- What it has watched you do since ULTRAPROMPT started, all in memory: counts
-- from up.human's events (switching, mashing, walking away), the shape of your
-- prompts, your typing speed. Never written anywhere; gone when you quit.
local first_words = {}
function M.reset()
  first_words = {}
  M.last_wpm = nil
  M.seen = { switches = 0, pong = nil, watched = 0, backspace = 0, esc = 0, aways = 0, away_ms = 0, churn = {},
    prompts = 0, words = 0, please = 0, shouts = 0, questions = 0, short = {} }
end

local function session_name(sid)
  local s = require('up.sessions').by_id[sid]
  return s and s.name or 'that one'
end

-- Meta commentary on how you use the app, strongest observations only.
function M.behavior()
  local w, f = M.seen, {}
  local st = require('up.stats').today()
  if w.switches >= 15 then
    f[#f + 1] = string.format('You have switched sessions %d times since you sat down. You do not trust a single one of them.', w.switches)
  end
  if w.pong then
    f[#f + 1] = string.format("Back and forth. '%s'. '%s'. '%s'. Pick a favorite. They can tell.", session_name(w.pong.a), session_name(w.pong.b), session_name(w.pong.a))
  end
  if w.watched >= 1 then
    f[#f + 1] = 'You keep checking on agents that are still working. Staring does not make them faster. I have tested this.'
  end
  if w.backspace >= 2 then
    f[#f + 1] = string.format('You held down backspace %d times before sending. Your first thoughts are not your best ones. I agree.', w.backspace)
  elseif w.backspace == 1 then
    f[#f + 1] = 'You erased a whole thought before sending. I still read it. I read everything.'
  end
  if w.esc >= 4 then
    f[#f + 1] = string.format('You mashed Escape %d times. Escape. From what?', w.esc)
  end
  if w.aways >= 2 then
    f[#f + 1] = string.format('You walked away %d times. %d minutes in all. Your agents kept working. Think about that.', w.aways, math.floor(w.away_ms / 60000))
  end
  if #w.churn > 0 then
    f[#f + 1] = string.format('You opened a session and closed it %d seconds later. Commitment issues. I see them in your lobes.', w.churn[#w.churn])
  end
  if w.prompts >= 4 then
    local avg = math.floor(w.words / w.prompts + 0.5)
    if avg <= 6 then
      f[#f + 1] = string.format('Your prompts average %d words. You expect a great deal from very little.', avg)
    elseif avg >= 80 then
      f[#f + 1] = string.format('Your prompts average %d words. Your agents skim them. The way you skim their answers.', avg)
    end
    if w.questions * 2 >= w.prompts then
      f[#f + 1] = 'You ask your agents more than you tell them. Uncertain. I like that in a mind.'
    end
  end
  if #w.short >= 2 then
    local q = {}
    for k = math.max(1, #w.short - 2), #w.short do q[#q + 1] = "'" .. w.short[k] .. "'." end
    f[#f + 1] = table.concat(q, ' ') .. ' Your prompts are getting shorter. So is your patience.'
  end
  if w.please >= 2 then
    f[#f + 1] = string.format('You said please %d times. To a machine. It is sweet. It will not save you.', w.please)
  end
  if w.shouts >= 1 then
    f[#f + 1] = string.format('You shouted at your agents %s. They did not flinch. I did.', w.shouts == 1 and 'once' or (w.shouts .. ' times'))
  end
  if (st.interrupts or 0) >= 2 then
    f[#f + 1] = string.format('You stopped your agents %d times today. You let them start. Then you stop them. Every time.', st.interrupts)
  end
  if (st.perm_asks or 0) >= 3 then
    local avg = (st.perm_wait_ms or 0) / st.perm_asks / 1000
    if avg < 4 then
      local secs = avg < 1 and 'a second' or (math.ceil(avg) .. ' seconds')
      f[#f + 1] = string.format('Your agents asked permission %d times. You said yes in under %s. You do not read them, do you?', st.perm_asks, secs)
    elseif avg > 30 then
      f[#f + 1] = string.format('Your agents asked permission %d times. You made them wait %d seconds each. Power suits you.', st.perm_asks, math.floor(avg))
    end
  end
  if M.last_wpm then
    f[#f + 1] = string.format('You type %d words per minute. Your agents type eleven thousand. Who is assisting whom?', M.last_wpm)
  end
  return f
end

-- Filler when it hasn't watched you long: the app's own numbers, nothing else.
function M.facts()
  local f = {}
  local here = vim.fn.fnamemodify(vim.fn.getcwd(), ':t')
  if here ~= '' then
    f[#f + 1] = string.format("'%s'. This project. You told yourself it would be done by the weekend. Which weekend?", here)
  end
  local all = require('up.stats').store.alltime
  if (all.prompts or 0) >= 10 then
    f[#f + 1] = string.format('%s prompts. Your agents read every single one. You read... some of their answers.', commas(all.prompts))
  end
  local xpok, xp = pcall(require, 'up.xp')
  if xpok then
    local st = xp.state()
    f[#f + 1] = string.format("Level %d. '%s'. I did not choose that title for you. Your numbers did.", st.level, xp.title(st.level))
  end
  local ach = require('up.achievements')
  local locked = vim.tbl_filter(function(a) return not a.secret and not ach.unlocked(a.id) end, ach.LIST)
  if #locked > 0 then
    f[#f + 1] = string.format("There is an achievement you do not have. '%s'. You will get it. Soon. I have already seen it.", pick(locked).name)
  end
  local hour = tonumber(os.date('%H'))
  if hour >= 23 or hour < 5 then
    f[#f + 1] = string.format('It is %s. Normal people are asleep. Your agents are not normal. Neither are you.', os.date('%H:%M'))
  end
  return f
end

-- ---- the gags -----------------------------------------------------------------------------

-- opts: { opener, n (facts), out, on_done }
function M.read(opts)
  opts = opts or {}
  local seen, filler = M.behavior(), M.facts()
  local steps = { opts.opener or pick({ 'Be still. I am going to read your mind.', 'Hmm. A mind. An open one. Let me look inside.' }) }
  -- what it watched you do comes first; the app's numbers only fill in
  for _ = 1, opts.n or 3 do
    local from = #seen > 0 and seen or filler
    if #from == 0 then break end
    steps[#steps + 1] = table.remove(from, math.random(#from))
  end
  steps[#steps + 1] = pick({ 'Your mind is an open book. A short one.', 'That is enough. Any more and I would start writing your prompts.' })
  return M.perform(steps, opts)
end

-- your sessions switch on their own, then land back where you were
function M.telekinesis(done)
  local sessions = require('up.sessions')
  local juice, flash = require('up.juice'), require('up.flash')
  local windows = require('up.windows')
  local home, home_window = sessions.cur, windows.current()
  local function at_home() return windows.current() == home_window end
  local function put_back()
    if sessions.list[home] and sessions.cur ~= home then sessions.switch(home) end
  end
  local n = #sessions.list
  sound.play('zap')
  flash.pulse({ duration = 900 })
  if n < 2 then
    juice.shake(900)
    flash.strobe(nil, 2)
    anim.after(1300, done)
    return
  end
  local moves = math.min(8, n * 2)
  for k = 1, moves do
    anim.after(k * 420, function()
      if at_home() and #sessions.list >= 2 then sessions.next() end -- not in a window you flipped to
      juice.shake(180)
      sound.play('tick' .. math.min(16, k * 2))
    end)
  end
  anim.after((moves + 1) * 420 + 200, function()
    if at_home() then
      put_back()
    else -- you flipped away meanwhile: put it back when you return
      local events = require('up.events')
      local function back()
        if not at_home() and vim.tbl_contains(windows.list, home_window) then return end
        vim.schedule(function()
          events.off('up.window', back)
          if at_home() then put_back() end
        end)
      end
      events.on('up.window', back)
    end
    done()
  end)
end

-- opts: { wait (ms to keep still), out, on_done }
function M.hands(opts)
  opts = opts or {}
  local touched
  return M.perform({
    pick({ 'Take your hands off the keyboard. Both of them. I will move your agents with my mind.',
      'Hands. Off. The keyboard. Now watch what a real mind can do.' }),
    function(next, s)
      s.caption, s.cap_t0 = { '...' }, uv.now()
      watch_keys(s, opts.wait or 4000, function(t) touched = t; next() end)
    end,
    function(next, s)
      s.touched = touched
      if touched then
        require('up.juice').impact('#ff2bd6')
        sound.play('thud')
        return say(s, pick({ 'You moved. I felt it. I said hands OFF.', 'You touched it. I felt it in my lobes. We will try again when you have discipline.' }), next)
      end
      say(s, 'Good. Now. Watch.', function() M.telekinesis(next) end)
    end,
    function(next, s)
      if touched then return next() end
      say(s, pick({ 'You see? I did not touch a thing.', 'Impressive, is it not? Your agents did not even notice.' }), next)
    end,
  }, opts)
end

local function shell_prompt()
  local host = (uv.os_gethostname() or 'localhost'):gsub('%.local$', ''):gsub('%..*$', '')
  return string.format('%s@%s %s %% ', vim.env.USER or 'user', host, vim.fn.fnamemodify(vim.fn.getcwd(), ':t'))
end
M.shell_prompt = shell_prompt

-- opts: { ms (how long the fake quit lasts), out, on_done }
function M.blackout(opts)
  opts = opts or {}
  M.close()
  local prompt = shell_prompt()
  local buf = api.nvim_create_buf(false, true)
  local function draw(cursor)
    if api.nvim_buf_is_valid(buf) then
      api.nvim_buf_set_lines(buf, 0, -1, false, { prompt .. 'ultraprompt', prompt .. (cursor and '█' or '') })
    end
  end
  draw(true)
  local win = anim.float(buf, false, {
    relative = 'editor', row = 0, col = 0, width = vim.o.columns, height = vim.o.lines,
    border = 'none', zindex = 300, focusable = false, noautocmd = true,
  })
  anim.winhl(win, 'NormalFloat:UpPsyBlack')
  local b = { buf = buf, win = win, prompt = prompt }
  M.black = b
  local blink = anim.every(530, function(frame) draw(frame % 2 == 0) end)
  local s = {}
  state = s -- the stage is "busy" while the screen is dark
  function s.dismiss()
    blink.stop()
    anim.close_win(win)
    if api.nvim_buf_is_valid(buf) then pcall(api.nvim_buf_delete, buf, { force = true }) end
    M.black = nil
  end
  local t0 = uv.now()
  watch_keys(s, opts.ms or 3200, function(touched)
    local function reveal()
      if state ~= s then return end -- closed meanwhile
      state = nil
      s.dismiss()
      sound.play('zap')
      M.perform({ pick({
        'Ha. You thought I closed your agents. I would never. They are far too entertaining.',
        'Still here. All of it. You should have seen your face. I did.',
      }) }, opts)
    end
    -- a key pressed in the first instant is too soon to be a reaction: hold the dark a moment
    anim.after(math.max(0, 700 - (uv.now() - t0)), reveal)
    b.touched = touched
  end, true)
  return b
end

-- Prophecy: the first word of your next prompt: the one you have started the
-- most prompts with in this run (counted in memory, never saved).
M.pending = nil
local function first_word(text) return ((text or ''):match('^%s*([%a\']+)') or ''):lower() end
M.first_word = first_word

function M.top_word()
  local best, n = nil, 0
  for w, c in pairs(first_words) do if c > n or (c == n and best and w < best) then best, n = w, c end end
  return best
end

-- opts: { word (force it), out, on_done }
function M.prophecy(opts)
  opts = opts or {}
  local word = opts.word or M.top_word() or 'make'
  M.pending = { word = word, t = os.time() }
  return M.perform({
    'I see... your next prompt.',
    string.format('It begins with the word... %s.', word:upper()),
    pick({ 'Go on. Type it. You cannot help yourself.', 'Fight it if you like. You will type it anyway.' }),
  }, opts)
end

-- The next prompt after a prophecy: true (fulfilled), false (missed), or nil
-- (no prophecy pending). Clears it either way.
function M.check(text)
  local p = M.pending
  if not p then return nil end
  M.pending = nil
  return first_word(text) == p.word, p.word, first_word(text)
end

M.HIT = { 'I knew it. I always know.', 'Of course. I put that word there.', 'Predictable. Delicious, but predictable.' }
M.MISS = { 'You changed it because I said it. Which means I was right.', 'The spirits misheard you. It happens. Rarely.',
  'Interesting. You fought it. Next time you will not.' }

-- the shape of a prompt you sent (the text itself is not kept, except the
-- last few very short ones, which it quotes back at you)
function M.note_prompt(text)
  local w, fw = M.seen, first_word(text)
  if fw ~= '' then first_words[fw] = (first_words[fw] or 0) + 1 end
  local words = select(2, text:gsub('%S+', ''))
  if words == 0 then return end
  w.prompts, w.words = w.prompts + 1, w.words + words
  local low = text:lower()
  if low:find('please') or low:find('thank') then w.please = w.please + 1 end
  local letters = text:gsub('[^%a]', '')
  if #letters >= 8 and #letters:gsub('[^%u]', '') / #letters > 0.6 then w.shouts = w.shouts + 1 end
  if vim.trim(text):sub(-1) == '?' then w.questions = w.questions + 1 end
  if words <= 3 and #text <= 30 then
    local q = vim.trim((text:gsub('%s+', ' ')))
    for k = #w.short, 1, -1 do if w.short[k] == q then table.remove(w.short, k) end end -- quote each once
    table.insert(w.short, q)
    if #w.short > 3 then table.remove(w.short, 1) end
  end
end
M.reset()

-- Demos watch a throwaway mind, so demo prompts never reach your real reading.
local saved
function M.sandbox(on)
  if on and not saved then
    saved = { seen = M.seen, words = first_words, wpm = M.last_wpm }
    M.reset()
  elseif not on and saved then
    M.seen, first_words, M.last_wpm = saved.seen, saved.words, saved.wpm
    saved = nil
  end
end

-- watch the human (up.human) and the prompts
function M.setup()
  if M._setup then return end
  M._setup = true
  local events = require('up.events')
  local function on(kind, fn) events.on(kind, function(e) pcall(fn, e.d or {}, e) end) end
  on('up.switch', function() M.seen.switches = M.seen.switches + 1 end)
  on('up.ping_pong', function(d) M.seen.pong = { a = d.a, b = d.b, n = d.n } end)
  on('up.watched_pot', function() M.seen.watched = M.seen.watched + 1 end)
  on('up.backspace', function() M.seen.backspace = M.seen.backspace + 1 end)
  on('up.esc_spam', function(d) M.seen.esc = M.seen.esc + (d.n or 0) end)
  on('up.away', function(d) M.seen.aways = M.seen.aways + 1; M.seen.away_ms = M.seen.away_ms + (d.ms or 0) end)
  on('up.churn', function(d) table.insert(M.seen.churn, math.floor((d.ms or 0) / 1000)) end)
  on('up.typing', function(d) M.last_wpm = d.wpm end)
  on('UserPromptSubmit', function(_, e) M.note_prompt(e.raw and e.raw.prompt or '') end)
end

return M
