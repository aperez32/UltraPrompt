-- Juice ("Juice it or lose it", TACTICS.md #5): small effects that make every
-- action feel like it hit something. Floating numbers that rise off a card,
-- coin showers and confetti bursts on a see-through layer (winblend 100: the
-- particles are bright, the sessions underneath stay readable), a shake for
-- whatever floats are up, and a quick impact flash.

local anim = require('up.anim')
local api = vim.api
local M = {}

local function define_hl()
  local set = function(n, o) api.nvim_set_hl(0, n, o) end
  set('UpJuiceLayer', { bg = '#000000' })
  set('UpPopGood', { fg = '#3dff8f', bold = true })
  set('UpPopBad', { fg = '#ff3b5c', bold = true })
  set('UpPopGold', { fg = '#ffd000', bold = true })
  set('UpPopInfo', { fg = '#3ff2ff', bold = true })
  set('UpPopFade', { fg = '#5b6676' })
  set('UpCoin1', { fg = '#ffd000', bold = true })
  set('UpCoin2', { fg = '#ffb000', bold = true })
  set('UpCoin3', { fg = '#fff27a', bold = true })
  for i, c in ipairs(require('up.banner').RAINBOW) do set('UpConf' .. i, { fg = c, bold = true }) end
end
define_hl()
api.nvim_create_autocmd('ColorScheme', { callback = define_hl })

-- ---- floating numbers ---------------------------------------------------------------

-- A short text that floats up and fades. opts: { row, col (editor cells),
-- hl = 'good'|'bad'|'gold'|'info', ms = 900, rise = 3 }
function M.popup(text, opts)
  opts = opts or {}
  local hl = ({ good = 'UpPopGood', bad = 'UpPopBad', gold = 'UpPopGold', info = 'UpPopInfo' })[opts.hl or 'good'] or opts.hl
  local w = vim.fn.strdisplaywidth(text)
  local row0 = math.max(0, math.min(vim.o.lines - 3, opts.row or (vim.o.lines - 6)))
  local col = math.max(0, math.min(vim.o.columns - w, opts.col or math.floor((vim.o.columns - w) / 2)))
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, { text })
  local win = api.nvim_open_win(buf, false, {
    relative = 'editor', row = row0, col = col, width = w, height = 1,
    style = 'minimal', zindex = 235, focusable = false, noautocmd = true,
  })
  vim.wo[win].winblend = 100
  vim.wo[win].winhighlight = 'NormalFloat:' .. hl
  local ms, rise = opts.ms or 900, opts.rise or 3
  local t0 = vim.uv.now()
  anim.every(60, function()
    if not api.nvim_win_is_valid(win) then return false end
    local p = (vim.uv.now() - t0) / ms
    if p >= 1 then
      anim.close_win(win)
      pcall(api.nvim_buf_delete, buf, { force = true })
      return false
    end
    api.nvim_win_set_config(win, { relative = 'editor', row = math.max(0, row0 - math.floor(rise * p + 0.5)), col = col })
    if p > 0.7 then vim.wo[win].winhighlight = 'NormalFloat:UpPopFade' end
  end)
  return win
end

-- Popup rising off a session's card in the sidebar (falls back to bottom right).
function M.popup_session(sid, text, hl)
  local sessions = require('up.sessions')
  local row, col
  local srow = require('up.sidebar').rows[sid]
  if srow and sessions.sidebar_open() then
    local pos = api.nvim_win_get_position(sessions.side_win)
    row = pos[1] + srow + 1
    col = pos[2] + require('up.sidebar').width - vim.fn.strdisplaywidth(text) - 2
  end
  return M.popup(text, { row = row, col = col, hl = hl })
end

-- ---- particles ----------------------------------------------------------------------

local layer -- shared see-through full-screen float
local particles = {}
local loop

local function ensure_layer()
  if layer and api.nvim_win_is_valid(layer.win) then return layer end
  local buf = api.nvim_create_buf(false, true)
  local win = api.nvim_open_win(buf, false, {
    relative = 'editor', row = 0, col = 0, width = vim.o.columns, height = math.max(1, vim.o.lines - 2),
    -- the bottom of the float stack: a see-through float shows the text of the
    -- windows below it but hides any float below it, so particles fall over
    -- the sessions and sidebar, behind banners, characters and the machine
    style = 'minimal', zindex = 1, focusable = false, noautocmd = true,
  })
  vim.wo[win].winblend = 100
  vim.wo[win].winhighlight = 'NormalFloat:UpJuiceLayer'
  layer = { buf = buf, win = win, ns = api.nvim_create_namespace('up.juice') }
  return layer
end

local function close_layer()
  if layer then
    anim.close_win(layer.win)
    pcall(api.nvim_buf_delete, layer.buf, { force = true })
    layer = nil
  end
end

local function step()
  local L = ensure_layer()
  local W, H = vim.o.columns, math.max(1, vim.o.lines - 2)
  local grid = {}
  local now = vim.uv.now()
  local alive = {}
  for _, p in ipairs(particles) do
    local age = (now - p.t0) / 1000
    if age < p.life then
      p.vy = p.vy + (p.g or 30) * 0.05
      p.x, p.y = p.x + p.vx * 0.05, p.y + p.vy * 0.05
      local r, c = math.floor(p.y + 0.5), math.floor(p.x + 0.5)
      if r >= 0 and r < H and c >= 0 and c < W then
        grid[r] = grid[r] or {}
        grid[r][c] = p
      end
      if p.y < H + 2 then alive[#alive + 1] = p end
    end
  end
  particles = alive
  -- one line per row; particles are 1 cell wide
  local lines, marks = {}, {}
  for r = 0, H - 1 do
    local row = grid[r]
    if not row then
      lines[r + 1] = ''
    else
      local cols = vim.tbl_keys(row)
      table.sort(cols)
      local parts, x, bytes = {}, 0, 0
      for _, c in ipairs(cols) do
        local p = row[c]
        local gap = string.rep(' ', c - x)
        parts[#parts + 1] = gap
        bytes = bytes + #gap
        parts[#parts + 1] = p.ch
        marks[#marks + 1] = { r, bytes, bytes + #p.ch, p.hl }
        bytes = bytes + #p.ch
        x = c + 1
      end
      lines[r + 1] = table.concat(parts)
    end
  end
  api.nvim_buf_set_lines(L.buf, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(L.buf, L.ns, 0, -1)
  for _, m in ipairs(marks) do pcall(api.nvim_buf_set_extmark, L.buf, L.ns, m[1], m[2], { end_col = m[3], hl_group = m[4] }) end
  if #particles == 0 then close_layer(); loop = nil; return false end
end

local function spawn(list)
  vim.list_extend(particles, list)
  if not loop then loop = anim.every(50, step) end
end

M.COIN_CHARS = { '$', '●', '¢', '$', '◉' }
M.CONF_CHARS = { '▪', '◆', '✦', '*', '•', '▴' }

-- Coins rain down from the top. opts: { n = 40, life = 2.2 }
function M.coins(opts)
  opts = opts or {}
  local list = {}
  for i = 1, opts.n or 40 do
    list[#list + 1] = {
      x = math.random(0, vim.o.columns - 1), y = -math.random(0, 12), vx = math.random(-4, 4), vy = math.random(4, 14),
      g = 24, life = opts.life or 2.4, t0 = vim.uv.now(), ch = M.COIN_CHARS[i % #M.COIN_CHARS + 1], hl = 'UpCoin' .. (i % 3 + 1),
    }
  end
  spawn(list)
end

-- Confetti bursts out of a point. opts: { row, col, n = 30, life = 1.4 }
function M.burst(opts)
  opts = opts or {}
  local cx = opts.col or math.floor(vim.o.columns / 2)
  local cy = opts.row or math.floor(vim.o.lines / 2)
  local list = {}
  for i = 1, opts.n or 30 do
    local a = math.random() * 2 * math.pi
    local sp = 8 + math.random() * 22
    list[#list + 1] = {
      x = cx, y = cy, vx = math.cos(a) * sp * 2, vy = math.sin(a) * sp - 10, -- cells are tall: x moves twice as fast
      g = 30, life = opts.life or 1.4, t0 = vim.uv.now(), ch = M.CONF_CHARS[i % #M.CONF_CHARS + 1], hl = 'UpConf' .. (i % 7 + 1),
    }
  end
  spawn(list)
end

-- Particles are { x, y (cells), vx, vy (cells/s), g (gravity), life (s), ch, hl }.
function M.spawn(list)
  local now = vim.uv.now()
  for _, p in ipairs(list) do p.t0 = p.t0 or now; p.g = p.g or 30 end
  spawn(list)
end

-- Embers rising off the top of a box (fire banners).
M.EMBER_HL = { 'UpCoin3', 'UpCoin1', 'UpCoin2', 'UpPopBad' }
function M.embers(row, col, w, n)
  local list = {}
  for _ = 1, n or 3 do
    list[#list + 1] = { x = col + math.random(0, math.max(0, w - 1)), y = row, vx = math.random(-3, 3), vy = -math.random(6, 14),
      g = 4, life = 1.0, ch = ({ '.', '˙', '*', '·' })[math.random(4)], hl = M.EMBER_HL[math.random(#M.EMBER_HL)] }
  end
  M.spawn(list)
end

function M.active() return #particles end
function M.layer_win() return layer and layer.win end

-- ---- shake and impact ------------------------------------------------------------------

-- Jitter every visible float of ours for `ms`.
function M.shake(ms)
  local wins = {}
  for _, w in ipairs(api.nvim_list_wins()) do
    local cfg = api.nvim_win_get_config(w)
    if cfg.relative == 'editor' and (cfg.zindex or 0) >= 150 and (cfg.zindex or 0) < 232 then
      wins[#wins + 1] = { w = w, row = cfg.row, col = cfg.col }
    end
  end
  local JIT = { { 0, 2 }, { 0, -2 }, { 1, 1 }, { -1, -1 }, { 0, 1 }, { 0, -1 } }
  local t0 = vim.uv.now()
  anim.every(40, function(frame)
    local done = vim.uv.now() - t0 >= (ms or 400)
    for _, x in ipairs(wins) do
      if api.nvim_win_is_valid(x.w) then
        local d = done and { 0, 0 } or JIT[frame % #JIT + 1]
        pcall(api.nvim_win_set_config, x.w, { relative = 'editor', row = math.max(0, x.row + d[1]), col = math.max(0, x.col + d[2]) })
      end
    end
    if done then return false end
  end)
end

-- A one-frame flash of color over everything.
function M.impact(color) require('up.flash').tint(color or '#ffffff', 70, 40) end

return M
