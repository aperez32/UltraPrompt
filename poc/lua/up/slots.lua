-- PROMPT SLOTS: now and then, sending a prompt pulls a slot machine. Lever,
-- spinning reels, chasing lights, and the classic casino tricks (TACTICS.md):
-- pulls come at random (variable-ratio), near misses put the jackpot symbol
-- one click off the line, small "wins" below the bet get the full lights and
-- coins (losses disguised as wins), and the last reel drags when a jackpot is
-- possible. Credits are fake and only ever buy bragging rights.
--
-- The outcome is decided first, then the reels are arranged to show it.

local anim = require('up.anim')
local sound = require('up.sound')
local banner = require('up.banner')
local flash = require('up.flash')
local api = vim.api
local uv = vim.uv
local M = {}

M.BET = 10
M.CHANCE = 0.3       -- per prompt
M.PITY = 4           -- a pull is guaranteed after this many prompts without one
M.COOLDOWN = 15000   -- ms between pulls
M.ODDS = { { 'jackpot', 0.04 }, { 'triple', 0.10 }, { 'pair', 0.30 }, { 'near', 0.22 }, { 'loss', 0.34 } }
M.PAYOUT = { jackpot = 500, triple = 50, pair = 5, near = 0, loss = 0 }
M.TITLE = { jackpot = 'J A C K P O T', triple = 'W I N N E R', pair = 'W I N !', near = 'S O   C L O S E', loss = 'N E X T   O N E' }

-- reel strip: every symbol is 3 cells wide
M.STRIP = { '7', 'BAR', '★', '◉', 'λ', '$', '✓', '♦', 'BAR', '★', 'λ', '$' }
local SYM_HL = { ['7'] = 'UpSlot7', BAR = 'UpSlotBar', ['★'] = 'UpSlotStar', ['◉'] = 'UpSlotEye', ['λ'] = 'UpSlotLam',
  ['$'] = 'UpSlotCash', ['✓'] = 'UpSlotCheck', ['♦'] = 'UpSlotDia' }

local ns = api.nvim_create_namespace('up.slots')
local LIGHTS = { '#ffd000', '#ff3b5c', '#00e5ff' }
local function define_hl()
  local set = function(n, o) api.nvim_set_hl(0, n, o) end
  set('UpSlotBg', { fg = '#c9b98a', bg = '#140805' })
  set('UpSlotFrame', { fg = '#b8860b', bg = '#140805', bold = true })
  set('UpSlotWin', { fg = '#ffffff', bg = '#2a0d10', bold = true })
  set('UpSlotBlur', { fg = '#5a4a3a', bg = '#140805' })
  set('UpSlotTitle', { fg = '#ffd000', bg = '#140805', bold = true })
  set('UpSlotMeter', { fg = '#ffd27a', bg = '#140805' })
  set('UpSlotLever', { fg = '#ff3b5c', bg = '#140805', bold = true })
  set('UpSlotOff', { fg = '#3a2a18', bg = '#140805' })
  for i, c in ipairs(LIGHTS) do set('UpSlotLight' .. i, { fg = c, bg = '#140805', bold = true }) end
  for i, c in ipairs(banner.RAINBOW) do set('UpSlotRain' .. i, { fg = c, bg = '#140805', bold = true }) end
  set('UpSlot7', { fg = '#ff2a2a', bg = '#2a0d10', bold = true })
  set('UpSlotBar', { fg = '#ffd000', bg = '#2a0d10', bold = true })
  set('UpSlotStar', { fg = '#fff27a', bg = '#2a0d10', bold = true })
  set('UpSlotEye', { fg = '#ffb000', bg = '#2a0d10', bold = true })
  set('UpSlotLam', { fg = '#3ff2ff', bg = '#2a0d10', bold = true })
  set('UpSlotCash', { fg = '#3dff8f', bg = '#2a0d10', bold = true })
  set('UpSlotCheck', { fg = '#7dffb0', bg = '#2a0d10', bold = true })
  set('UpSlotDia', { fg = '#ff5cf0', bg = '#2a0d10', bold = true })
end
define_hl()
api.nvim_create_autocmd('ColorScheme', { callback = define_hl })

-- ---- bank (fake credits, saved next to the telemetry) ------------------------------

local function bank_path() return require('up.events').dir() .. '/slots.json' end
function M.bank()
  if not M._bank then
    M._bank = { credits = 100, pulls = 0, jackpots = 0, won = 0, bet = 0, biggest = 0, bailouts = 0 }
    local f = io.open(bank_path(), 'r')
    if f then
      local ok, data = pcall(vim.json.decode, f:read('*a'))
      f:close()
      if ok and type(data) == 'table' then M._bank = vim.tbl_extend('force', M._bank, data) end
    end
  end
  return M._bank
end
local function save()
  if require('up.stats').persist == false then return end
  local f = io.open(bank_path(), 'w')
  if f then f:write(vim.json.encode(M.bank())); f:close() end
end

-- ---- outcome -> reel targets ----------------------------------------------------------

local N = #M.STRIP
local function wrap(i) return (i - 1) % N + 1 end
local function where(sym, pred)
  local out = {}
  for i, s in ipairs(M.STRIP) do if s == sym and (not pred or pred(i)) then out[#out + 1] = i end end
  return out
end
local function pick(t) return t[math.random(#t)] end
local function any_but(...)
  local no = {}
  for _, s in ipairs({ ... }) do no[s] = true end
  local c = {}
  for i, s in ipairs(M.STRIP) do if not no[s] then c[#c + 1] = i end end
  return pick(c)
end

function M.roll()
  local r = math.random()
  for _, o in ipairs(M.ODDS) do
    if r < o[2] then return o[1] end
    r = r - o[2]
  end
  return 'loss'
end

-- strip index on the payline for each reel
function M.arrange(outcome)
  if outcome == 'jackpot' then
    return { pick(where('7')), pick(where('7')), pick(where('7')) }
  elseif outcome == 'triple' then
    local s = pick({ 'BAR', '★', 'λ', '$' })
    return { pick(where(s)), pick(where(s)), pick(where(s)) }
  elseif outcome == 'pair' then
    local a = any_but('7')
    local s = M.STRIP[a]
    return { a, pick(where(s)), any_but(s) }
  elseif outcome == 'near' then
    -- two sevens on the line, the third one click below it
    local below = {}
    for i = 1, N do if M.STRIP[wrap(i + 1)] == '7' and M.STRIP[i] ~= '7' then below[#below + 1] = i end end
    return { pick(where('7')), pick(where('7')), pick(below) }
  else
    local a = any_but()
    local b = any_but(M.STRIP[a])
    return { a, b, any_but(M.STRIP[a], M.STRIP[b]) }
  end
end

-- ---- drawing ---------------------------------------------------------------------------

local W, H = 41, 11
local CELL = 7

local function center(s, w)
  local d = vim.fn.strdisplaywidth(s)
  local l = math.floor((w - d) / 2)
  return string.rep(' ', l) .. s .. string.rep(' ', w - d - l)
end

-- lines + highlight spans for the current state
local function draw(st, frame)
  local lines, marks = {}, {}
  local function mark(row, s, e, hl) marks[#marks + 1] = { row, s, e, hl } end
  local bright = st.phase == 'result' and st.outcome ~= 'loss' and st.outcome ~= 'near'
  local function light(i)
    if st.phase == 'result' and st.outcome == 'loss' then return 'UpSlotOff' end
    if bright then return 'UpSlotRain' .. ((i + frame) % #banner.RAINBOW + 1) end
    local speed = st.anticipation and 1 or 2
    return ((i + math.floor(frame / speed)) % 3 == 0) and ('UpSlotLight' .. ((i % 3) + 1)) or 'UpSlotOff'
  end
  -- top lights row
  local top = {}
  for i = 1, (W - 1) / 2 do top[i] = '●' end
  lines[1] = ' ' .. table.concat(top, ' ') .. ' '
  -- title
  local title = st.phase == 'result' and M.TITLE[st.outcome] or 'P R O M P T   S L O T S'
  if st.phase == 'result' and st.outcome ~= 'loss' and frame % 6 < 2 then title = '' end
  lines[2] = '●' .. center(title, W - 2) .. '●'
  -- reels box
  local function row_sym(r, off)
    local idx = wrap(math.floor(st.pos[r]) + off)
    return M.STRIP[idx]
  end
  lines[3] = '●  ┌' .. string.rep('─', CELL) .. '┬' .. string.rep('─', CELL) .. '┬' .. string.rep('─', CELL) .. '┐       '
  for k, off in ipairs({ -1, 0, 1 }) do
    local cells = {}
    for r = 1, 3 do cells[r] = center(row_sym(r, off), CELL) end
    local pay = off == 0
    lines[3 + k] = (pay and '●▶ │' or '●  │') .. table.concat(cells, '│') .. (pay and '│ ◀     ' or '│       ')
  end
  lines[7] = '●  └' .. string.rep('─', CELL) .. '┴' .. string.rep('─', CELL) .. '┴' .. string.rep('─', CELL) .. '┘       '
  local b = M.bank()
  local meter = string.format('CREDITS %d  BET %d  WIN %d', b.credits, M.BET, st.phase == 'result' and st.payout or 0)
  lines[8] = '●' .. center(meter, W - 2) .. '●'
  lines[9] = ' ' .. table.concat(top, ' ') .. ' '
  -- pad every line to W display cells
  for i, l in ipairs(lines) do
    local d = vim.fn.strdisplaywidth(l)
    if d < W then lines[i] = l .. string.rep(' ', W - d) end
  end
  -- right edge lights and the lever (in the right margin of rows 2..8)
  local knob = 2 + math.floor((st.lever or 0) * 4 + 0.5)
  for row = 2, 8 do
    local chars = vim.fn.split(lines[row], '\\zs')
    local ch = ' '
    if row == knob then ch = '◉' elseif row > knob and row < 8 then ch = '║' elseif row == 8 then ch = '╨' end
    chars[W - 2] = ch
    chars[W] = '●'
    lines[row] = table.concat(chars)
  end

  -- highlights: base, lights, title, meter, reels, lever
  for row = 1, #lines do mark(row - 1, 0, #lines[row], 'UpSlotFrame') end
  local li = 0
  for row = 1, #lines do
    local col = 0
    for ch in lines[row]:gmatch('[%z\1-\127\194-\244][\128-\191]*') do
      if ch == '●' then li = li + 1; mark(row - 1, col, col + #ch, light(li)) end
      if ch == '◉' or ch == '║' or ch == '╨' then mark(row - 1, col, col + #ch, 'UpSlotLever') end
      col = col + #ch
    end
  end
  if title ~= '' then
    local l = lines[2]
    local s = l:find(title, 1, true)
    if s then mark(1, s - 1, s - 1 + #title, bright and ('UpSlotRain' .. (frame % #banner.RAINBOW + 1)) or 'UpSlotTitle') end
  end
  do
    local s = lines[8]:find(meter, 1, true)
    if s then mark(7, s - 1, s - 1 + #meter, 'UpSlotMeter') end
  end
  for k, off in ipairs({ -1, 0, 1 }) do
    local row = 3 + k
    local col = lines[row]:find('│', 1, true) + 2 -- 0-based byte just after the first │
    for r = 1, 3 do
      local sym = row_sym(r, off)
      local cell_bytes = #center(sym, CELL)
      local hl = (st.spinning[r] or off ~= 0) and 'UpSlotBlur' or (SYM_HL[sym] or 'UpSlotWin')
      if off == 0 and not st.spinning[r] and st.phase == 'result' and st.outcome ~= 'loss' and st.outcome ~= 'near'
        and st.win_cells[r] and frame % 4 < 2 then
        hl = 'UpSlotWin'
      end
      mark(row - 1, col, col + cell_bytes, hl)
      col = col + cell_bytes + 3 -- │
    end
  end
  return lines, marks
end

-- ---- the pull ----------------------------------------------------------------------------

-- A random spot on the stage (not over the sidebar), away from banners on screen.
function M.spot()
  local banner = require('up.banner')
  local A = banner.area()
  local h = 9
  local best
  for _ = 1, 12 do
    local r = { row = A.row + math.random(0, math.max(0, A.h - h - 2)), col = A.col + math.random(0, math.max(0, A.w - W - 1)), w = W, h = h }
    local free = true
    for _, b in ipairs(banner.active()) do
      local o = b.rect
      if o and r.row < o.row + o.h and o.row < r.row + r.h and r.col < o.col + o.w and o.col < r.col + r.w then free = false end
    end
    best = best or r
    if free then best = r break end
  end
  return best.row, best.col
end

local current = nil
function M.is_open() return current ~= nil end

-- opts: { outcome (force), speed (time multiplier, tests), row, col, on_done(st) }
function M.pull(opts)
  opts = opts or {}
  if current then return nil end
  local sp = opts.speed or 1
  local outcome = opts.outcome or M.roll()
  local targets = M.arrange(outcome)
  local b = M.bank()
  if b.credits < M.BET then
    b.credits = b.credits + 100
    b.bailouts = b.bailouts + 1
    require('up.events').emit({ src = 'up', kind = 'up.slot', d = { outcome = 'bailout' } })
    banner.toast('BAILOUT! the house spots you 100 credits', { kind = 'warn' })
  end
  b.credits = b.credits - M.BET
  b.bet = b.bet + M.BET
  b.pulls = b.pulls + 1

  local st = {
    outcome = outcome, targets = targets, payout = M.PAYOUT[outcome] or 0,
    pos = { math.random(N), math.random(N), math.random(N) }, spinning = { false, false, false },
    phase = 'lever', lever = 0, t0 = uv.now(),
  }
  -- a jackpot is possible when the first two reels match: drag the third
  st.anticipation_possible = M.STRIP[targets[1]] == M.STRIP[targets[2]]
  if outcome == 'pair' then st.win_cells = { true, true, false } else st.win_cells = { true, true, true } end
  current = st

  local buf = api.nvim_create_buf(false, true)
  local row, col = opts.row, opts.col
  if not row or not col then row, col = M.spot() end
  local win = api.nvim_open_win(buf, false, {
    relative = 'editor', row = row, col = col, width = W, height = 9,
    style = 'minimal', border = 'none', zindex = 205, focusable = false, noautocmd = true,
  })
  vim.wo[win].winhighlight = 'NormalFloat:UpSlotBg'
  st.buf, st.win = buf, win

  -- schedule (ms from start, scaled)
  local T = function(ms) return st.t0 + ms * sp end
  local stop_at = { T(900), T(1300), T(1700) }
  if st.anticipation_possible then stop_at[3] = T(2700) end
  local DECEL = { 70, 110, 170 } -- last three clicks of each reel slow down
  local reel = {}
  for r = 1, 3 do reel[r] = { decel = nil } end
  local result_until

  sound.play('lever')

  local function finish()
    if current ~= st then return end
    current = nil
    st.loop.stop()
    anim.close_win(win)
    if api.nvim_buf_is_valid(buf) then pcall(api.nvim_buf_delete, buf, { force = true }) end
    if opts.on_done then opts.on_done(st) end
  end
  st.close = finish

  local function settle()
    st.phase = 'result'
    st.result_at = uv.now()
    b.credits = b.credits + st.payout
    b.won = b.won + st.payout
    b.biggest = math.max(b.biggest, st.payout)
    if outcome == 'jackpot' then b.jackpots = b.jackpots + 1 end
    save()
    require('up.events').emit({ src = 'up', kind = 'up.slot', d = { outcome = outcome, payout = st.payout } })
    local hold = 1800
    if outcome == 'jackpot' then
      hold = 3200
      sound.play('jackpot')
      flash.pulse({ duration = 2500 })
      flash.strobe(nil, 8)
      banner.show('JACKPOT', { sub = string.format('+%d CREDITS · 7 7 7', st.payout), ms = 2600, sound = 'streak', now = true, style = 'slam' })
    elseif outcome == 'triple' then
      sound.play('win')
      flash.pulse({ duration = 1200 })
      banner.show('WINNER', { sub = string.format('+%d CREDITS', st.payout), ms = 1600, style = 'neon' })
    elseif outcome == 'pair' then
      -- paid back less than the bet, celebrated like a win anyway
      sound.play('win')
      sound.play('coin')
    elseif outcome == 'near' then
      sound.play('womp')
      hold = 2200
    else
      sound.play('thud')
    end
    result_until = uv.now() + hold * math.max(sp, 0.25)
  end

  st.loop = anim.every(40, function(frame)
    if current ~= st or not api.nvim_win_is_valid(win) then finish(); return false end
    local now = uv.now()
    if st.phase == 'lever' then
      st.lever = math.min(1, (now - st.t0) / (250 * sp))
      if st.lever >= 1 then
        st.phase = 'spin'
        st.spinning = { true, true, true }
        sound.play('spin')
      end
    elseif st.phase == 'spin' then
      st.lever = math.max(0, st.lever - 0.25)
      local spinning = false
      for r = 1, 3 do
        if st.spinning[r] then
          local rr = reel[r]
          if not rr.decel and now >= stop_at[r] then
            -- jump (invisible at full speed) to 3 clicks before the target, then slow clicks
            st.pos[r] = wrap(st.targets[r] - 3)
            rr.decel = 1
            rr.next = now + DECEL[1] * sp
          end
          if rr.decel then
            if now >= rr.next then
              st.pos[r] = wrap(math.floor(st.pos[r]) + 1)
              rr.decel = rr.decel + 1
              if rr.decel > 3 then
                st.pos[r] = st.targets[r]
                st.spinning[r] = false
                sound.play('stop')
                if r == 2 and st.anticipation_possible then
                  st.anticipation = true
                  sound.play('tension')
                end
              else
                rr.next = now + DECEL[rr.decel] * sp
              end
            end
          else
            st.pos[r] = wrap(math.floor(st.pos[r]) + 1)
          end
          spinning = spinning or st.spinning[r]
        end
      end
      if not spinning then st.anticipation = false; settle() end
    elseif st.phase == 'result' then
      if now >= result_until then finish(); return false end
    end
    local lines, marks = draw(st, frame)
    st.lines = lines
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    for _, m in ipairs(marks) do pcall(api.nvim_buf_set_extmark, buf, ns, m[1], m[2], { end_col = m[3], hl_group = m[4] }) end
  end)
  return st
end

-- ---- when to pull -------------------------------------------------------------------------

M.since = 0
M.last_end = 0
-- Called on every prompt: pull at random, guaranteed after PITY prompts.
function M.maybe()
  if M.hold then return nil end
  if current or uv.now() - M.last_end < M.COOLDOWN then
    M.since = M.since + 1
    return nil
  end
  M.since = M.since + 1
  if M.since < M.PITY and math.random() >= M.CHANCE then return nil end
  M.since = 0
  return M.pull({ on_done = function() M.last_end = uv.now() end })
end

-- payline symbols of a pull (tests)
function M.payline(st) return { M.STRIP[st.pos[1]], M.STRIP[st.pos[2]], M.STRIP[st.pos[3]] } end

return M
