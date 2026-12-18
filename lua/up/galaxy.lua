-- THE ELDER SPIRAL: an original sage who is a spiral galaxy. Ancient, calm,
-- and fond of telling you what the cosmos thinks of your prompts ("He who
-- controls the prompts controls the universe").
--
-- No model file: a few thousand stars on two logarithmic-spiral arms around a
-- dense core, with pink nebula knots, tilted toward you and turning slowly.
-- Each frame projects them onto the terminal and shades every cell by how
-- much starlight lands in it, donut-style ('.,-~:;=!*#$@'), colored by what
-- dominates there: the warm core, the blue-white arms, the pink nebulae. It
-- spins in out of a point of light, its core pulses while it speaks, and it
-- collapses back to a point when it is done.

local sound = require('up.sound')
local anim = require('up.anim')
local api = vim.api
local uv = vim.uv
local M = {}

M.NAME = 'THE ELDER SPIRAL'
-- a voice from across the void: Grandpa, slowed and deepened, doubled, in a
-- vast reverb (sound.say's 'cosmic' fx, tools/voice_fx.py)
M.VOICE = 'Grandpa (English (US))'
M.RATE = 165
M.FX = { fx = 'cosmic', fx_slow = 0.88 }

M.LINES = {
  'He who controls the prompts controls the universe.',
  'A billion stars, and not one of them has read your README.',
  'The context window is finite. The universe is not. Spend your tokens as I spend my light: slowly.',
  'Every agent you spawn is a star being born. Most of them will burn out by Monday.',
  'I have watched civilizations rise and fall. Your weekend project will do both by Sunday.',
  'Light from my rim takes a hundred thousand years to reach my heart. Your build can take five minutes.',
  'To ask well is to be answered well. To ask "fix it" is to be answered... eventually.',
  'Entropy always wins, young prompter. But today, you shipped.',
  'The wise one reads the diff. The wiser one reads it before pressing enter.',
  'All code returns to stardust. Commit anyway.',
}

-- When you keep checking on an agent that is still working.
M.WATCH_LINES = {
  'A watched agent never finishes. Look at the stars instead.',
  'Your agent is working. The universe is expanding. Neither needs you to supervise.',
  'I waited ten billion years for a single star to form. You can wait a minute for a build.',
  'Lift your eyes from the card, young prompter. The tokens flow without you.',
}
-- After a long while with nothing running and nothing sent.
M.IDLE_LINES = {
  'A star that stops burning becomes a black hole. Prompt something.',
  'The universe expands while you sit still. Your agents could be expanding too.',
  'Even the void has more going on than your terminal right now.',
  'I have seen galaxies collide with more urgency than this session.',
}
-- After a prompt in capital letters.
M.SHOUT_LINES = {
  'Shout into the void if you must. The void has heard worse.',
  'Capital letters do not travel faster than light, young prompter.',
  'Even a supernova is quieter than that prompt.',
  'Rage is a red giant: brief, bright, and then you start over.',
}

local CHARS = '.,-~:;=!*#$@'
local W, H, CAP = 84, 28, 3 -- resized to the screen in speak()
local ASPECT = 2.1          -- a terminal cell is about twice as tall as wide
local TILT = math.rad(52)   -- how far the disk leans back from facing you
local ENTER, EXIT = 1.4, 0.9 -- seconds to spin in / collapse

local PAL = {
  bg = '#03030a',
  core = { '#21170a', '#33240f', '#4a3414', '#664719', '#855c1e', '#a67425', '#c48f35', '#dcab4e', '#ecc56f', '#f6db96', '#fcecc0', '#fff8e6' },
  arm = { '#0a1026', '#101a3a', '#16254f', '#1e3266', '#28427f', '#355699', '#476db2', '#5e87c8', '#7ba2d9', '#9fbde6', '#c6d8f1', '#eef4ff' },
  nebula = { '#22081a', '#330c27', '#4a1238', '#63184a', '#7f205e', '#9c2c73', '#b83d89', '#cf559f', '#e073b5', '#ec97c9', '#f5bddd', '#ffe4f1' },
  field = { '#1a1a2e', '#2c2c48', '#4a4a6e' },
  text = '#d8e4ff', title = '#f6db96', border = '#1e3266',
}
local CLASSES = { 'core', 'arm', 'nebula' }

local function define_hl()
  local bg = PAL.bg
  for _, cls in ipairs(CLASSES) do
    for i, c in ipairs(PAL[cls]) do api.nvim_set_hl(0, 'UpGal' .. cls .. i, { fg = c, bg = bg, bold = i >= 11 }) end
  end
  for i, c in ipairs(PAL.field) do api.nvim_set_hl(0, 'UpGalField' .. i, { fg = c, bg = bg }) end
  api.nvim_set_hl(0, 'UpGalSpark', { fg = '#ffffff', bg = bg, bold = true })
  api.nvim_set_hl(0, 'UpGalBg', { fg = PAL.text, bg = bg })
  api.nvim_set_hl(0, 'UpGalText', { fg = PAL.text, bg = bg, italic = true })
  api.nvim_set_hl(0, 'UpGalTitle', { fg = PAL.title, bg = bg, bold = true })
  api.nvim_set_hl(0, 'UpGalBorder', { fg = PAL.border, bg = bg })
end
define_hl()
api.nvim_create_autocmd('ColorScheme', { callback = define_hl })

-- ---- the stars ------------------------------------------------------------------------------

-- its own generator, so the galaxy is the same every time and the app's
-- math.random is left alone
local function rng(seed)
  local s = seed
  local function u()
    s = (s * 1103515245 + 12345) % 2147483648
    return s / 2147483648
  end
  local function g() -- gaussian
    local a, b = math.max(1e-9, u()), u()
    return math.sqrt(-2 * math.log(a)) * math.cos(2 * math.pi * b)
  end
  return u, g
end

local stars, field
-- { r, th (angle at rest), z, b (brightness), cls (1 core, 2 arm, 3 nebula) }
function M.stars()
  if stars then return stars end
  stars, field = {}, {}
  local u, g = rng(31)
  local ARMS, WIND = 2, 1 / math.tan(math.rad(14)) -- logarithmic spiral, 14 degree pitch
  -- the arms
  for _ = 1, 2600 do
    local arm = math.floor(u() * ARMS)
    local r = 0.13 + 0.87 * u() ^ 0.8
    local th = arm * 2 * math.pi / ARMS + WIND * math.log(r / 0.08) * 0.62 + g() * (0.09 + 0.09 * r)
    stars[#stars + 1] = { r = r, th = th, z = g() * 0.02, b = 0.3 + 0.45 * u() * (1.15 - r), cls = 2 }
  end
  -- nebulae: pink knots strung along the arms
  for _ = 1, 26 do
    local arm = math.floor(u() * ARMS)
    local r0 = 0.25 + 0.6 * u()
    local th0 = arm * 2 * math.pi / ARMS + WIND * math.log(r0 / 0.08) * 0.62
    for _ = 1, 9 do
      stars[#stars + 1] = { r = r0 + g() * 0.02, th = th0 + g() * 0.05, z = g() * 0.01, b = 0.9 + 0.5 * u(), cls = 3 }
    end
  end
  -- the core: a bright, dense bulge
  for _ = 1, 700 do
    local r = math.abs(g()) * 0.075
    stars[#stars + 1] = { r = r, th = u() * 2 * math.pi, z = g() * 0.04, b = 1.2 + 1.4 * u(), cls = 1 }
  end
  -- a thin haze of disk stars between the arms
  for _ = 1, 400 do
    stars[#stars + 1] = { r = 0.1 + 0.9 * u(), th = u() * 2 * math.pi, z = g() * 0.02, b = 0.12 * u(), cls = 2 }
  end
  -- the far field: background stars that only twinkle
  for _ = 1, 140 do field[#field + 1] = { u(), u(), u() } end
  return stars
end

-- ---- one frame -----------------------------------------------------------------------------

local function compose(s, now)
  local t = (now - s.t0) / 1000
  -- in: grows out of a point while spinning down; out: collapses spinning up
  local scale, spin
  if s.done_at then
    local p = math.min(1, (now - s.done_at) / 1000 / EXIT)
    scale = 1 - p * p
    spin = s.spin_at_done + 4 * p * p
  else
    local p = math.min(1, t / ENTER)
    scale = 0.04 + 0.96 * (1 - (1 - p) ^ 3)
    spin = 0.16 * t + 2.5 * (1 - (1 - p) ^ 2)
    s.spin_now = spin
  end
  local pulse = s.speaking and (1.25 + 0.35 * math.sin(t * 9)) or 1
  local wob = 0.04 * math.sin(t * 0.7)

  local total = H + CAP
  local light, wt = {}, {}
  for r = 1, H do
    light[r], wt[r] = {}, {}
    for c = 1, W do light[r][c] = 0; wt[r][c] = { 0, 0, 0 } end
  end
  local cx, cy = (W + 1) / 2, (H + 1) / 2
  local sx = W * 0.47 * scale
  local sy = sx / ASPECT
  local ct, st = math.cos(TILT + wob), math.sin(TILT + wob)
  for _, p in ipairs(stars) do
    local th = p.th + spin * (0.6 + 0.5 / (p.r + 0.5)) -- inner stars turn a little faster
    local x, y = p.r * math.cos(th), p.r * math.sin(th)
    local yy = y * ct - p.z * st
    local c = math.floor(cx + x * sx + 0.5)
    local r = math.floor(cy + yy * sy + 0.5)
    if r >= 1 and r <= H and c >= 1 and c <= W then
      local b = p.b * (p.cls == 1 and pulse or (s.speaking and 1.1 or 1))
      light[r][c] = light[r][c] + b
      wt[r][c][p.cls] = wt[r][c][p.cls] + b
    end
  end

  local grid, hls = {}, {}
  for r = 1, total do
    grid[r], hls[r] = {}, {}
    for c = 1, W do grid[r][c], hls[r][c] = ' ', nil end
  end
  -- the far field twinkles behind everything
  for i, f in ipairs(field) do
    local c, r = 1 + math.floor(f[1] * (W - 1)), 1 + math.floor(f[2] * (H - 1))
    local tw = math.sin(t * (1.5 + 3 * f[3]) + i)
    if tw > -0.2 then grid[r][c], hls[r][c] = tw > 0.85 and '+' or '.', 'UpGalField' .. (tw > 0.6 and 3 or (tw > 0.2 and 2 or 1)) end
  end
  -- the galaxy: starlight per cell, shaded and colored
  local gain = 0.3 / math.max(0.25, scale)
  for r = 1, H do
    for c = 1, W do
      local l = light[r][c]
      if l > 0 then
        local lv = math.max(1, math.min(12, math.ceil((1 - math.exp(-l * gain)) * 12)))
        local w = wt[r][c]
        -- the core's warm light wins where it is a fair share: a golden heart
        local k = (w[1] * 2.5 >= w[2] and w[1] >= w[3]) and 1 or (w[3] > w[2] and 3 or 2)
        if lv >= 4 and math.random() < 0.006 then
          grid[r][c], hls[r][c] = '✦', 'UpGalSpark'
        else
          grid[r][c], hls[r][c] = CHARS:sub(lv, lv), 'UpGal' .. CLASSES[k] .. lv
        end
      end
    end
  end
  -- what it says: typewriter under the galaxy
  local chars = s.speaking and math.floor((now - s.cap_t0) / 60) or math.huge
  local shown = 0
  for i, cap in ipairs(s.caption) do
    if i > CAP then break end
    local take = math.max(0, math.min(#cap, chars - shown))
    shown = shown + take
    local text = cap:sub(1, take)
    local c0 = math.max(1, math.floor((W - #cap) / 2) + 1)
    for j = 1, #text do grid[H + i][c0 + j - 1], hls[H + i][c0 + j - 1] = text:sub(j, j), 'UpGalText' end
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

local function wrap(text, w)
  local lines, cur = {}, ''
  for word in text:gmatch('%S+') do
    if #cur + #word + 1 > w then lines[#lines + 1] = cur; cur = word
    else cur = cur == '' and word or (cur .. ' ' .. word) end
  end
  if cur ~= '' then lines[#lines + 1] = cur end
  return lines
end

-- ---- the visit ----------------------------------------------------------------------------

local state = nil
function M.is_open() return state ~= nil end

-- Speak one or more lines (a random one of M.LINES when none).
-- opts: { out (render speech to files with this prefix), on_done }
function M.speak(lines, opts)
  opts = opts or {}
  M.close()
  if type(lines) == 'string' then lines = { lines } end
  lines = lines or { M.LINES[math.random(#M.LINES)] }
  M.stars()
  -- render the voice while it spins in, so it speaks the moment it arrives
  for _, l in ipairs(lines) do sound.prerender(l, vim.tbl_extend('force', M.FX, { voice = M.VOICE, rate = M.RATE })) end
  W = math.min(84, vim.o.columns - 4)
  H = math.min(28, vim.o.lines - CAP - 6)
  local s = { t0 = uv.now(), cap_t0 = uv.now(), caption = {}, said = {}, frames = 0, lines = lines }
  state = s
  local buf = api.nvim_create_buf(false, true)
  local win = api.nvim_open_win(buf, false, {
    relative = 'editor', row = math.max(0, math.floor((vim.o.lines - H - CAP) / 2) - 2),
    col = math.floor((vim.o.columns - W) / 2) - 1, width = W, height = H + CAP,
    style = 'minimal', border = 'rounded', title = ' ✧ ' .. M.NAME .. ' ✧ ', title_pos = 'center',
    zindex = 200, focusable = false, noautocmd = true,
  })
  vim.wo[win].winhighlight = 'NormalFloat:UpGalBg,FloatBorder:UpGalBorder,FloatTitle:UpGalTitle'
  s.buf, s.win = buf, win
  sound.play('cosmos')

  s.loop = anim.every(70, function()
    if state ~= s or not api.nvim_win_is_valid(win) then return false end
    local now = uv.now()
    if s.done_at and now - s.done_at > EXIT * 1000 + 100 then
      M.close()
      if opts.on_done then opts.on_done(s) end
      return false
    end
    local out, marks = compose(s, now)
    api.nvim_buf_set_lines(buf, 0, -1, false, out)
    require('up.paint').set(buf, marks)
    s.frames = s.frames + 1
  end)

  -- once it has spun in, it speaks its lines one after another
  local i = 0
  local function nxt()
    if state ~= s then return end
    i = i + 1
    local text = lines[i]
    if not text then
      anim.after(900, function()
        if state ~= s then return end
        s.caption = {}
        s.spin_at_done = s.spin_now or 0
        s.done_at = uv.now()
      end)
      return
    end
    s.caption, s.cap_t0, s.speaking = wrap(text, W - 4), uv.now(), true
    s.said[#s.said + 1] = text
    sound.say(text, {
      voice = M.VOICE, rate = M.RATE, priority = 2, fx = M.FX.fx, fx_slow = M.FX.fx_slow,
      out = opts.out and (opts.out .. #s.said .. '.wav') or nil,
      on_exit = function()
        if state ~= s then return end
        s.speaking = false
        anim.after(700, nxt)
      end,
    })
  end
  anim.after(math.floor(ENTER * 1000), nxt)
  return s
end

function M.close()
  local s = state
  if not s then return end
  state = nil
  if s.loop then s.loop.stop() end
  if s.speaking then sound.stop_speech() end
  anim.close_win(s.win)
  if api.nvim_buf_is_valid(s.buf) then pcall(api.nvim_buf_delete, s.buf, { force = true }) end
end

return M
