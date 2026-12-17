-- Banners: big text in ten styles, at different places on the screen.
--
--   slam      rainbow rows in a double border, shakes          center / anywhere
--   stamp     heavy border, thunks down with a white flash     corners, edges
--   slide     flies in from the left, holds, exits right       a band (top / mid / bottom)
--   ticker    LED strip scrolling across the whole width       top or bottom
--   neon      rounded sign that flickers on, pink and cyan     top corners
--   glitch    rows tear sideways, characters corrupt           anywhere
--   fire      rows burn yellow to red, embers rise             bottom, center
--   drop      falls from the top, bounces, falls away          any column
--   zoom      grows small -> medium -> huge lettering          center / anywhere
--   assemble  the letters fly in from all over, then explode   anywhere
--
-- Lettering comes from FIGlet fonts (up.figlet) or our block font. Up to
-- MAX_ACTIVE banners show at once if they don't overlap; the rest queue by
-- importance (opts.tier). Banners stay out of the sidebar.

local font = require('up.font')
local figlet = require('up.figlet')
local anim = require('up.anim')
local api = vim.api
local uv = vim.uv
local M = {}

M.RAINBOW = { '#ff0055', '#ff8800', '#ffee00', '#33ff66', '#00e5ff', '#6c5cff', '#ff33cc' }
M.STYLES = { 'slam', 'stamp', 'slide', 'ticker', 'neon', 'glitch', 'fire', 'drop', 'zoom', 'assemble' }
M.MAX_ACTIVE = 2
M.MAX_QUEUE = 5

local ns = api.nvim_create_namespace('up.banner')
local TONES = {
  good = { '#3dff8f', '#b4ffd6', '#06140c' }, bad = { '#ff3b5c', '#ffa0ae', '#1a0508' },
  gold = { '#ffd000', '#fff3a6', '#1a1200' }, info = { '#22d3d0', '#a6fffc', '#041416' },
  hot = { '#ff4fd8', '#3ff2ff', '#12041a' },
}
local FIRE = { '#fff6c0', '#ffe14a', '#ffb000', '#ff6a00', '#ff2a00', '#a80f00', '#5a0500' }

local function define_hl()
  local set = function(n, o) api.nvim_set_hl(0, n, o) end
  for i, c in ipairs(M.RAINBOW) do
    set('UpBanner' .. i, { fg = c, bold = true })
    set('UpBannerBorder' .. i, { fg = c, bg = '#0a0a12', bold = true })
  end
  set('UpBannerBg', { bg = '#0a0a12', fg = '#ffffff' })
  set('UpBanClear', { bg = '#000000' })
  for k, t in pairs(TONES) do
    set('UpBan_' .. k .. 'A', { fg = t[1], bg = t[3], bold = true })
    set('UpBan_' .. k .. 'B', { fg = t[2], bg = t[3], bold = true })
    set('UpBan_' .. k .. 'Bg', { fg = t[1], bg = t[3] })
  end
  set('UpBanWhite', { fg = '#000000', bg = '#ffffff', bold = true })
  set('UpBanWhiteFg', { fg = '#ffffff', bg = TONES.bad[3], bold = true })
  set('UpBanDim', { fg = '#3a3a4a', bg = '#08080c' })
  set('UpBanLed', { fg = '#ffb000', bg = '#140900', bold = true })
  set('UpBanLed2', { fg = '#ff5a00', bg = '#140900', bold = true })
  for i, c in ipairs(FIRE) do set('UpBanFire' .. i, { fg = c, bg = '#0c0300', bold = true }) end
  set('UpBanFireBg', { bg = '#0c0300' })
  for i, c in ipairs(M.RAINBOW) do set('UpBanRain' .. i, { fg = c, bold = true }) end
end
define_hl()
api.nvim_create_autocmd('ColorScheme', { callback = define_hl })

-- ---- geometry -------------------------------------------------------------------------

local function dw(s) return vim.fn.strdisplaywidth(s) end
local function cpart(s, start, len) return vim.fn.strcharpart(s, start, len) end
local function center_line(s, w)
  local pad = math.max(0, w - dw(s))
  local left = math.floor(pad / 2)
  return string.rep(' ', left) .. s .. string.rep(' ', pad - left)
end

-- The stage: the editor minus the sidebar, the status line and the command line.
function M.area()
  local left = 0
  local sessions = package.loaded['up.sessions']
  if sessions and sessions.sidebar_open and sessions.sidebar_open() then left = require('up.sidebar').width + 1 end
  return { row = 0, col = left, h = math.max(5, vim.o.lines - vim.o.cmdheight - 1), w = math.max(20, vim.o.columns - left) }
end

local active, queue = {}, {}
function M.active() return active end
function M.queued() return #queue end

local function overlaps(a, b)
  return a.row < b.row + b.h + 1 and b.row < a.row + a.h + 1 and a.col < b.col + b.w + 1 and b.col < a.col + a.w + 1
end

-- Where a w x h box can go for these anchors, avoiding active banners.
local function place(w, h, anchors, force)
  local A = M.area()
  local function at(anchor)
    local jr, jc = math.random(-1, 1), math.random(-3, 3)
    local mid_r, mid_c = A.row + math.floor((A.h - h) / 2), A.col + math.floor((A.w - w) / 2)
    local pos = ({
      center = { mid_r, mid_c, true },
      top = { A.row + 1, mid_c + jc }, bottom = { A.row + A.h - h - 2, mid_c + jc },
      left = { mid_r + jr, A.col + 2 }, right = { mid_r + jr, A.col + A.w - w - 2 },
      tl = { A.row + 1 + math.random(0, 2), A.col + 2 + math.random(0, 4) }, tr = { A.row + 1 + math.random(0, 2), A.col + A.w - w - 2 - math.random(0, 4) },
      bl = { A.row + A.h - h - 2 - math.random(0, 2), A.col + 2 + math.random(0, 4) }, br = { A.row + A.h - h - 6 - math.random(0, 2), A.col + A.w - w - 2 - math.random(0, 4) },
      random = { A.row + math.random(0, math.max(0, A.h - h - 2)), A.col + math.random(0, math.max(0, A.w - w - 1)) },
    })[anchor] or { mid_r, mid_c }
    local r = { row = math.max(A.row, math.min(pos[1], A.row + A.h - h - 1)), col = math.max(A.col, math.min(pos[2], A.col + A.w - w)), w = w, h = h }
    return r
  end
  local list = vim.deepcopy(anchors)
  for i = #list, 2, -1 do local j = math.random(i); list[i], list[j] = list[j], list[i] end
  table.insert(list, 'random')
  table.insert(list, 'random')
  for _, anchor in ipairs(list) do
    local r = at(anchor)
    local free = true
    for _, b in ipairs(active) do if b.rect and overlaps(r, b.rect) then free = false end end
    if free or force then return r end
  end
  return nil
end

-- Lettering for text, as wide as fits: FIGlet font of a size class, else the
-- block font, else plain capitals.
local function ascii(text)
  return (text:gsub('×', 'X'):gsub('−', '-'):gsub('·', '-'):gsub('—', '-'):gsub('[\128-\255]+', ''))
end
M.ascii = ascii

local function art(text, size, maxw, avoid)
  text = ascii(text)
  local lines, name = figlet.fit(text, size, maxw, avoid)
  if lines then return lines, name end
  local b = font.render(text)
  if dw(b[1]) <= maxw then return b, 'block' end
  return { text:upper() }, 'plain'
end

local function content(lines, sub, pad)
  local w = 0
  for _, l in ipairs(lines) do w = math.max(w, dw(l)) end
  if sub then w = math.max(w, dw(sub)) end
  w = w + (pad or 4)
  local body = {}
  for i, l in ipairs(lines) do body[i] = center_line(l, w) end
  if sub then
    body[#body + 1] = string.rep(' ', w)
    body[#body + 1] = center_line(sub, w)
  end
  return body, w
end

local function open(rect, lines, o)
  o = o or {}
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local win = api.nvim_open_win(buf, false, {
    relative = 'editor', row = rect.row, col = rect.col, width = math.max(1, rect.w - (o.border and 2 or 0)),
    height = math.max(1, rect.h - (o.border and 2 or 0)), style = 'minimal', border = o.border or 'none',
    zindex = o.zindex or 250, focusable = false, noautocmd = true,
  })
  if o.hl then vim.wo[win].winhighlight = o.hl end
  if o.blend then vim.wo[win].winblend = o.blend end
  return win, buf
end

local function paint(buf, rows) -- rows: { [row] = hl } whole-line highlights (0-based rows)
  if not api.nvim_buf_is_valid(buf) then return end
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  for r, hl in pairs(rows) do
    if lines[r + 1] then pcall(api.nvim_buf_set_extmark, buf, ns, r, 0, { end_col = #lines[r + 1], hl_group = hl }) end
  end
end

local function ease_out(p) return 1 - (1 - p) ^ 3 end
local function ease_in(p) return p ^ 3 end
local function bounce(p)
  local n, d = 7.5625, 2.75
  if p < 1 / d then return n * p * p
  elseif p < 2 / d then p = p - 1.5 / d; return n * p * p + 0.75
  elseif p < 2.5 / d then p = p - 2.25 / d; return n * p * p + 0.9375
  else p = p - 2.625 / d; return n * p * p + 0.984375 end
end

-- ---- styles: setup(h, c) -> step(frame, elapsed_ms) --------------------------------------
-- c = { text, sub, ms, tone, maxw } ; h.rect must be set, h.win/h.buf are the main float

local S = {}

S.slam = function(h, c)
  local lines = art(c.text, 'any', c.maxw - 6)
  local body, w = content(lines, c.sub)
  local rect = place(w + 2, #body + 2, { 'center', 'center', 'top', 'bottom' }, c.now)
  if not rect then return nil end
  h.rect = rect
  h.win, h.buf = open(rect, body, { border = 'double', hl = 'NormalFloat:UpBannerBg,FloatBorder:UpBannerBorder1' })
  local JIT = { { 0, -2 }, { 0, 2 }, { -1, 1 }, { 1, -1 }, { 0, -1 }, { 0, 1 } }
  local n = #lines
  return function(frame)
    local rows = {}
    for i = 1, n do rows[i - 1] = 'UpBanner' .. ((i + frame) % #M.RAINBOW + 1) end
    paint(h.buf, rows)
    vim.wo[h.win].winhighlight = 'NormalFloat:UpBannerBg,FloatBorder:UpBannerBorder' .. (frame % #M.RAINBOW + 1)
    local d = frame <= 8 and JIT[frame % #JIT + 1] or { 0, 0 }
    api.nvim_win_set_config(h.win, { relative = 'editor', row = rect.row + d[1], col = rect.col + d[2] })
  end
end

S.stamp = function(h, c)
  local tone = c.tone or 'bad'
  local lines = art(c.text, 'medium', c.maxw - 8)
  local body, w = content(lines, c.sub and ('[ ' .. c.sub .. ' ]'), 6)
  local rect = place(w + 2, #body + 2, { 'tl', 'tr', 'bl', 'br', 'left', 'right' }, c.now)
  if not rect then return nil end
  h.rect = rect
  local heavy = { '┏', '━', '┓', '┃', '┛', '━', '┗', '┃' }
  h.win, h.buf = open(rect, body, { border = heavy, hl = 'NormalFloat:UpBanWhite,FloatBorder:UpBanWhite' })
  local base = 'NormalFloat:UpBan_' .. tone .. 'Bg,FloatBorder:UpBan_' .. tone .. 'A'
  return function(frame, e)
    if frame == 3 then
      vim.wo[h.win].winhighlight = base
      local rows = {}
      for i = 1, #lines do rows[i - 1] = 'UpBan_' .. tone .. 'A' end
      paint(h.buf, rows)
    end
    local d = (frame == 3 and { 1, 1 }) or (frame == 4 and { -1, 0 }) or { 0, 0 }
    api.nvim_win_set_config(h.win, { relative = 'editor', row = rect.row + d[1], col = rect.col + d[2] })
    if e > c.ms - 300 then vim.wo[h.win].winhighlight = 'NormalFloat:UpBanDim,FloatBorder:UpBanDim' end
  end
end

-- draw lines at editor (row, col), clipped to the screen, in window win
local function clipped(h, lines, row, col)
  local W, H = vim.o.columns, vim.o.lines - 1
  local w, n = 0, #lines
  for _, l in ipairs(lines) do w = math.max(w, dw(l)) end
  local c0, r0 = math.max(0, -col), math.max(0, -row)
  local vw = math.min(w - c0, W - math.max(col, 0))
  local vh = math.min(n - r0, H - math.max(row, 0))
  if vw < 1 or vh < 1 then
    if api.nvim_win_is_valid(h.win) then api.nvim_win_set_config(h.win, { hide = true }) end
    return false
  end
  local out = {}
  for i = 1, vh do out[i] = cpart(lines[r0 + i] or '', c0, vw) end
  api.nvim_buf_set_lines(h.buf, 0, -1, false, out)
  api.nvim_win_set_config(h.win, { relative = 'editor', row = math.max(row, 0), col = math.max(col, 0), width = vw, height = vh, hide = false })
  return true, r0
end

S.slide = function(h, c)
  local lines = art(c.text, 'any', c.maxw - 4)
  local body, w = content(lines, c.sub, 4)
  local rect = place(w, #body, { 'top', 'center', 'bottom' }, c.now)
  if not rect then return nil end
  h.rect = rect
  h.win, h.buf = open({ row = rect.row, col = 0, w = 1, h = 1 }, { '' }, { hl = 'NormalFloat:UpBanClear' })
  local PAL = { 'UpBanRain5', 'UpBanRain6', 'UpBanRain7', 'UpBanRain1', 'UpBanRain2' }
  return function(frame, e)
    local x
    if e < 350 then x = math.floor(-w + (rect.col + w) * ease_out(e / 350))
    elseif e > c.ms - 350 then x = rect.col + math.floor((vim.o.columns - rect.col) * ease_in((e - (c.ms - 350)) / 350))
    else x = rect.col end
    local shown, r0 = clipped(h, body, rect.row, x)
    if shown then
      local rows = {}
      for i = 1, #lines do
        local rr = i - 1 - r0
        if rr >= 0 then rows[rr] = PAL[(i + math.floor(frame / 2)) % #PAL + 1] end
      end
      paint(h.buf, rows)
    end
  end
end

S.ticker = function(h, c)
  local A = M.area()
  local lines = art(c.text, 'small', A.w - 10)
  local gap = '   ★   '
  local rows = {}
  for i, l in ipairs(lines) do rows[i] = l .. gap end
  if c.sub then rows[#rows + 1] = c.sub:upper() .. '  ·  ' end
  local period = {}
  for i, r in ipairs(rows) do period[i] = vim.fn.strchars(r) end
  local rep = {}
  for i, r in ipairs(rows) do rep[i] = r:rep(math.ceil((A.w * 2) / math.max(1, period[i])) + 2) end
  local rect = place(A.w, #rows, { 'top', 'bottom' }, c.now)
  if not rect then return nil end
  rect.col, rect.w = A.col, A.w
  h.rect = rect
  h.win, h.buf = open(rect, {}, { hl = 'NormalFloat:UpBanLed' })
  return function(frame)
    local out = {}
    for i, r in ipairs(rep) do
      local sub_row = c.sub and i == #rep
      local off = sub_row and (period[i] - (frame % period[i])) or ((frame * 2) % period[i])
      out[i] = cpart(r, off, A.w)
    end
    api.nvim_buf_set_lines(h.buf, 0, -1, false, out)
    local hl = {}
    for i = 1, #out do hl[i - 1] = (c.sub and i == #out) and 'UpBanLed2' or 'UpBanLed' end
    paint(h.buf, hl)
  end
end

S.neon = function(h, c)
  local lines = art(c.text, math.random() < 0.5 and 'small' or 'medium', c.maxw - 6)
  local body, w = content(lines, c.sub, 6)
  local rect = place(w + 2, #body + 2, { 'tl', 'tr', 'top' }, c.now)
  if not rect then return nil end
  h.rect = rect
  h.win, h.buf = open(rect, body, { border = 'rounded', hl = 'NormalFloat:UpBanDim,FloatBorder:UpBanDim' })
  local POWER = { 1, 0, 0, 1, 0, 1, 1, 0, 1 }
  local n = #lines
  return function(frame)
    local on = POWER[frame] or (math.random() > 0.08 and 1 or 0)
    if on == 1 then
      vim.wo[h.win].winhighlight = 'NormalFloat:UpBan_hotBg,FloatBorder:UpBan_hotA'
      local rows = {}
      for i = 1, n do rows[i - 1] = (i + math.floor(frame / 6)) % 2 == 0 and 'UpBan_hotA' or 'UpBan_hotB' end
      if c.sub then rows[#body - 1] = 'UpBan_hotB' end
      paint(h.buf, rows)
    else
      vim.wo[h.win].winhighlight = 'NormalFloat:UpBanDim,FloatBorder:UpBanDim'
      paint(h.buf, {})
    end
  end
end

S.glitch = function(h, c)
  local lines = art(c.text, 'medium', c.maxw - 10)
  local body, w = content(lines, c.sub, 8)
  local rect = place(w, #body, { 'random', 'center', 'tl', 'br' }, c.now)
  if not rect then return nil end
  h.rect = rect
  h.win, h.buf = open(rect, body, { hl = 'NormalFloat:UpBan_badBg' })
  local GL = { '░', '▒', '▓', '▚', '▞', '█', '╳' }
  local COL = { 'UpBan_badA', 'UpBan_infoA', 'UpBanWhiteFg', 'UpBan_badB' }
  return function(frame)
    local out, rows = {}, {}
    for i, l in ipairs(body) do
      local chars = vim.fn.split(l, '\\zs')
      if math.random() < 0.06 * #chars / 10 then
        for _ = 1, math.random(1, 4) do chars[math.random(#chars)] = GL[math.random(#GL)] end
      end
      local s = table.concat(chars)
      local off = math.random() < 0.3 and math.random(-3, 3) or 0
      if off > 0 then s = string.rep(' ', off) .. cpart(s, 0, vim.fn.strchars(s) - off)
      elseif off < 0 then s = cpart(s, -off, vim.fn.strchars(s)) .. string.rep(' ', -off) end
      out[i] = s
      rows[i - 1] = (i <= #lines) and COL[math.random(#COL)] or 'UpBan_badB'
    end
    api.nvim_buf_set_lines(h.buf, 0, -1, false, out)
    paint(h.buf, rows)
    local j = math.random() < 0.4 and { math.random(-1, 1), math.random(-2, 2) } or { 0, 0 }
    api.nvim_win_set_config(h.win, { relative = 'editor', row = rect.row + j[1], col = rect.col + j[2] })
  end
end

S.fire = function(h, c)
  local lines = art(c.text, 'large', c.maxw - 4)
  local body, w = content(lines, c.sub, 4)
  local rect = place(w, #body, { 'bottom', 'center', 'bottom' }, c.now)
  if not rect then return nil end
  h.rect = rect
  h.win, h.buf = open(rect, body, { hl = 'NormalFloat:UpBanFireBg' })
  local n = #lines
  return function(frame)
    local rows = {}
    for i = 1, n do
      -- hottest at the bottom of the letters
      local base = math.floor((n - i) / math.max(1, n - 1) * 5) + 1
      rows[i - 1] = 'UpBanFire' .. math.max(1, math.min(#FIRE, base + math.random(-1, 1)))
    end
    if c.sub then rows[#body - 1] = 'UpBanFire2' end
    paint(h.buf, rows)
    if frame % 2 == 0 then require('up.juice').embers(rect.row, rect.col + 2, rect.w - 4, 3) end
  end
end

S.drop = function(h, c)
  local tone = c.tone or 'gold'
  local lines = art(c.text, 'medium', c.maxw - 4)
  local body, w = content(lines, c.sub, 4)
  local rect = place(w, #body, { 'random', 'center', 'top' }, c.now)
  if not rect then return nil end
  h.rect = rect
  h.win, h.buf = open({ row = 0, col = rect.col, w = 1, h = 1 }, { '' }, { hl = 'NormalFloat:UpBan_' .. tone .. 'Bg' })
  return function(frame, e)
    local y
    if e < 700 then y = math.floor(-#body + (rect.row + #body) * bounce(e / 700))
    elseif e > c.ms - 300 then y = rect.row + math.floor(vim.o.lines * ease_in((e - (c.ms - 300)) / 300))
    else y = rect.row end
    local shown, r0 = clipped(h, body, y, rect.col)
    if shown then
      local rows = {}
      for i = 1, #body do
        local rr = i - 1 - r0
        if rr >= 0 then rows[rr] = (i <= #lines) and ('UpBan_' .. tone .. ((i + math.floor(frame / 3)) % 2 == 0 and 'A' or 'B')) or ('UpBan_' .. tone .. 'B') end
      end
      paint(h.buf, rows)
    end
  end
end

S.zoom = function(h, c)
  local steps = {}
  for _, size in ipairs({ 'small', 'medium', 'large' }) do
    local l, name = figlet.fit(ascii(c.text), size, c.maxw - 6, steps[#steps] and steps[#steps].name)
    if l then steps[#steps + 1] = { lines = l, name = name } end
  end
  if #steps == 0 then steps = { { lines = art(c.text, 'any', c.maxw - 6) } } end
  local bodies = {}
  for i, s in ipairs(steps) do
    local b, w = content(s.lines, c.sub)
    bodies[i] = { body = b, w = w, n = #s.lines }
  end
  local last = bodies[#bodies]
  local rect = place(last.w + 2, #last.body + 2, { 'center', 'random' }, c.now)
  if not rect then return nil end
  h.rect = rect
  local cr, cc = rect.row + math.floor(rect.h / 2), rect.col + math.floor(rect.w / 2)
  h.win, h.buf = open(rect, last.body, { border = 'double', hl = 'NormalFloat:UpBannerBg,FloatBorder:UpBannerBorder1' })
  local cur = 0
  return function(frame, e)
    local i = math.min(#bodies, math.floor(e / 160) + 1)
    if i ~= cur then
      cur = i
      local b = bodies[i]
      api.nvim_buf_set_lines(h.buf, 0, -1, false, b.body)
      api.nvim_win_set_config(h.win, { relative = 'editor', width = b.w, height = #b.body,
        row = math.max(0, cr - math.floor((#b.body + 2) / 2)), col = math.max(0, cc - math.floor((b.w + 2) / 2)) })
      if i == #bodies then vim.wo[h.win].winhighlight = 'NormalFloat:UpBanWhite,FloatBorder:UpBanWhite' end
    elseif i == #bodies then
      vim.wo[h.win].winhighlight = 'NormalFloat:UpBannerBg,FloatBorder:UpBannerBorder' .. (frame % #M.RAINBOW + 1)
    end
    local rows = {}
    for r = 1, bodies[i].n do rows[r - 1] = 'UpBanner' .. ((r + frame) % #M.RAINBOW + 1) end
    paint(h.buf, rows)
  end
end

S.assemble = function(h, c)
  local A = M.area()
  local lines = art(c.text, 'any', c.maxw - 4)
  local body, w = content(lines, c.sub, 2)
  local rect = place(w, #body, { 'center', 'random', 'top', 'bottom' }, c.now)
  if not rect then return nil end
  h.rect = rect
  -- each inked cell flies from a random spot to its place
  local cells = {}
  for r, l in ipairs(body) do
    for ci, ch in ipairs(vim.fn.split(l, '\\zs')) do
      if ch ~= ' ' then
        cells[#cells + 1] = { ch = ch, tr = rect.row + r - 1 - A.row, tc = rect.col + ci - 1 - A.col,
          sr = math.random(0, A.h - 1), sc = math.random(0, A.w - 1), hl = r <= #lines and ('UpBanRain' .. (r % #M.RAINBOW + 1)) or 'UpBanRain3' }
      end
    end
  end
  -- a see-through layer low in the float stack (it would hide floats below it)
  h.win, h.buf = open({ row = A.row, col = A.col, w = A.w, h = A.h }, {}, { zindex = 3, blend = 100, hl = 'NormalFloat:UpBanClear' })
  local exploded = false
  return function(frame, e)
    if e > c.ms - 450 then
      if not exploded then
        exploded = true
        local list = {}
        for _, cell in ipairs(cells) do
          local a = math.random() * 2 * math.pi
          list[#list + 1] = { x = A.col + cell.tc, y = A.row + cell.tr, vx = math.cos(a) * math.random(10, 40), vy = math.sin(a) * math.random(6, 20) - 6,
            g = 30, life = 1.0, ch = cell.ch, hl = cell.hl }
        end
        require('up.juice').spawn(list)
        api.nvim_buf_set_lines(h.buf, 0, -1, false, {})
      end
      return
    end
    local p = ease_out(math.min(1, e / 700))
    local grid = {}
    for _, cell in ipairs(cells) do
      local r = math.floor(cell.sr + (cell.tr - cell.sr) * p + 0.5)
      local col = math.floor(cell.sc + (cell.tc - cell.sc) * p + 0.5)
      if r >= 0 and r < A.h and col >= 0 and col < A.w then
        grid[r] = grid[r] or {}
        grid[r][col] = cell
      end
    end
    local out, marks = {}, {}
    for r = 0, A.h - 1 do
      local row = grid[r]
      if not row then out[r + 1] = '' else
        local cols = vim.tbl_keys(row)
        table.sort(cols)
        local parts, x, bytes = {}, 0, 0
        for _, col in ipairs(cols) do
          local cell = row[col]
          local gap = string.rep(' ', col - x)
          parts[#parts + 1] = gap
          bytes = bytes + #gap
          parts[#parts + 1] = cell.ch
          marks[#marks + 1] = { r, bytes, bytes + #cell.ch, (p >= 1 and frame % 4 < 2) and ('UpBanRain' .. ((r + frame) % #M.RAINBOW + 1)) or cell.hl }
          bytes = bytes + #cell.ch
          x = col + 1
        end
        out[r + 1] = table.concat(parts)
      end
    end
    api.nvim_buf_set_lines(h.buf, 0, -1, false, out)
    api.nvim_buf_clear_namespace(h.buf, ns, 0, -1)
    for _, m in ipairs(marks) do pcall(api.nvim_buf_set_extmark, h.buf, ns, m[1], m[2], { end_col = m[3], hl_group = m[4] }) end
  end
end

-- ---- show / queue ------------------------------------------------------------------------

local last_style
local function pick_style()
  local s
  repeat s = M.STYLES[math.random(#M.STYLES)] until s ~= last_style
  return s
end

local function tier(q) return q.opts.tier or 2 end
local function take(better)
  local best
  for i, q in ipairs(queue) do if not best or better(q, queue[best]) then best = i end end
  return best and table.remove(queue, best) or nil
end

local show_next

-- opts: { sub, ms = 1800, sound, tier = 2, now (skip the queue), style (else
-- random), tone ('good'|'bad'|'gold'|'info'|'hot' for stamp / drop) }
-- -> handle { win, buf, frames, style, close() } or nil when queued
function M.show(text, opts)
  opts = opts or {}
  if not opts.now and #active >= M.MAX_ACTIVE then
    table.insert(queue, { text = text, opts = opts })
    while #queue > M.MAX_QUEUE do take(function(a, b) return tier(a) < tier(b) end) end
    return nil
  end
  local style = opts.style or pick_style()
  last_style = style
  local A = M.area()
  local h = { text = text, style = style, frames = 0, t0 = uv.now(), wins = {} }
  local c = { text = text, sub = opts.sub, ms = opts.ms or 1800, tone = opts.tone, maxw = A.w, now = opts.now }
  if style == 'ticker' or style == 'assemble' or style == 'slide' or style == 'drop' then c.ms = c.ms + 600 end -- motion needs time
  local ok, step = pcall(S[style] or S.slam, h, c)
  if not ok then vim.notify('ultraprompt banner (' .. style .. '): ' .. tostring(step), vim.log.levels.WARN); step = nil end
  if not step then
    if h.win then anim.close_win(h.win) end
    if opts.now then return nil end
    table.insert(queue, { text = text, opts = opts }) -- no room right now
    return nil
  end
  table.insert(active, h)
  local loop
  function h.close()
    if h.closed then return end
    h.closed = true
    if loop then loop.stop() end
    anim.close_win(h.win)
    if h.buf and api.nvim_buf_is_valid(h.buf) then pcall(api.nvim_buf_delete, h.buf, { force = true }) end
    for i, x in ipairs(active) do if x == h then table.remove(active, i) break end end
    vim.schedule(show_next)
  end
  loop = anim.every(50, function(frame)
    h.frames = frame
    local e = uv.now() - h.t0
    if e >= c.ms or not api.nvim_win_is_valid(h.win) then h.close(); return false end
    step(frame, e)
  end)
  if opts.sound then require('up.sound').play(opts.sound) end
  return h
end

show_next = function()
  while #active < M.MAX_ACTIVE and #queue > 0 do
    local q = take(function(a, b) return tier(a) > tier(b) end)
    local o = vim.deepcopy(q.opts)
    if #queue > 0 then o.ms = math.min(o.ms or 1800, 1300) end -- hurry while others wait
    local h = M.show(q.text, o)
    if not h then break end -- no room: it went back in the queue
  end
end

-- close everything (tests, demos)
function M.clear()
  queue = {}
  for _, h in ipairs(vim.list_extend({}, active)) do h.close() end
end

-- ---- toasts: small stacked notices, bottom right ------------------------------

local toasts = {}
local TOAST_HL = {
  done = { fg = '#3dff8f', bg = '#06140c' }, alert = { fg = '#ff3b5c', bg = '#1a0508' },
  info = { fg = '#22d3d0', bg = '#041416' }, warn = { fg = '#ffb000', bg = '#1a1200' },
}
for k, v in pairs(TOAST_HL) do
  api.nvim_set_hl(0, 'UpToast' .. k, { fg = v.fg, bg = v.bg, bold = true })
end

local function restack()
  local row = vim.o.lines - 4
  for i = #toasts, 1, -1 do
    local t = toasts[i]
    if api.nvim_win_is_valid(t.win) then
      api.nvim_win_set_config(t.win, { relative = 'editor', row = row - 2, col = vim.o.columns - t.w - 3 })
      row = row - 3
    end
  end
end

-- opts: { kind = 'done'|'alert'|'info'|'warn', ms = 4000 }
function M.toast(text, opts)
  opts = opts or {}
  local kind = opts.kind or 'info'
  local w = math.min(vim.o.columns - 6, vim.fn.strdisplaywidth(text) + 2)
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, { ' ' .. text })
  local win = api.nvim_open_win(buf, false, {
    relative = 'editor', row = vim.o.lines - 6, col = vim.o.columns - w - 3, width = w, height = 1,
    style = 'minimal', border = 'rounded', zindex = 260, focusable = false, noautocmd = true,
  })
  vim.wo[win].winhighlight = 'NormalFloat:UpToast' .. kind .. ',FloatBorder:UpToast' .. kind
  local t = { win = win, buf = buf, w = w, text = text, kind = kind }
  table.insert(toasts, t)
  while #toasts > 5 do
    local old = table.remove(toasts, 1)
    anim.close_win(old.win)
  end
  restack()
  anim.after(opts.ms or 4000, function()
    for i, x in ipairs(toasts) do if x == t then table.remove(toasts, i) break end end
    anim.close_win(win)
    if api.nvim_buf_is_valid(buf) then pcall(api.nvim_buf_delete, buf, { force = true }) end
    restack()
  end)
  return t
end

function M.toasts() return toasts end

return M
