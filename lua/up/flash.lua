-- Flashing colors: pulse UI highlight groups through a palette, and tint the
-- whole screen (including Claude's own output) with a see-through overlay.

local anim = require('up.anim')
local api = vim.api
local M = {}

M.GROUPS = { 'StatusLine', 'StatusLineNC', 'WinSeparator', 'FloatBorder', 'UpSidebarHead', 'UpSidebarCur' }
M.HOT = { '#ff0055', '#ffee00', '#00e5ff', '#33ff66', '#ff33cc', '#ff8800' }

local pulse = nil -- { saved = {group = hl}, loop }

local function restore()
  if not pulse then return end
  pulse.loop.stop()
  for g, hl in pairs(pulse.saved) do api.nvim_set_hl(0, g, hl) end
  pulse = nil
end

-- Cycle UI chrome colors. opts: { colors, ms (step), duration }
-- Changing a global highlight makes Neovim work out every window's colors
-- again and redraw the whole screen, so steps are no shorter than they need.
function M.pulse(opts)
  opts = opts or {}
  local colors = opts.colors or M.HOT
  restore()
  local saved = {}
  for _, g in ipairs(M.GROUPS) do saved[g] = api.nvim_get_hl(0, { name = g, link = false }) end
  local deadline = vim.uv.now() + (opts.duration or 1200)
  local p = { saved = saved }
  p.loop = anim.every(opts.ms or 140, function(frame)
    if vim.uv.now() >= deadline then
      if pulse == p then restore() end
      return false
    end
    local c = colors[frame % #colors + 1]
    api.nvim_set_hl(0, 'StatusLine', { fg = '#000000', bg = c, bold = true })
    api.nvim_set_hl(0, 'StatusLineNC', { fg = '#000000', bg = c })
    api.nvim_set_hl(0, 'WinSeparator', { fg = c, bold = true })
    api.nvim_set_hl(0, 'FloatBorder', { fg = c, bold = true })
    api.nvim_set_hl(0, 'UpSidebarHead', { fg = '#000000', bg = c, bold = true })
    api.nvim_set_hl(0, 'UpSidebarCur', { fg = c, bold = true })
  end)
  pulse = p
  return p
end

function M.pulsing() return pulse ~= nil end

-- Full-screen see-through overlay. Blank cells of a blended float show the
-- text underneath, so everything gets tinted. blend: 0 opaque .. 100 invisible
function M.tint(color, ms, blend)
  local hl = 'UpTint' .. color:gsub('#', '')
  api.nvim_set_hl(0, hl, { bg = color })
  local buf = api.nvim_create_buf(false, true)
  local win = anim.float(buf, false, {
    relative = 'editor', row = 0, col = 0, width = vim.o.columns, height = math.max(1, vim.o.lines - 1),
    zindex = 240, focusable = false, noautocmd = true,
  })
  anim.winhl(win, 'NormalFloat:' .. hl)
  vim.wo[win].winblend = blend or 70
  local t = { win = win, buf = buf }
  function t.close()
    anim.close_win(win)
    if api.nvim_buf_is_valid(buf) then pcall(api.nvim_buf_delete, buf, { force = true }) end
  end
  anim.after(ms or 90, t.close)
  return t
end

-- A few quick tints in a row.
function M.strobe(colors, n, ms)
  colors = colors or M.HOT
  ms = ms or 70
  local i = 0
  anim.every(ms * 2, function()
    i = i + 1
    if i > (n or 6) then return false end
    M.tint(colors[i % #colors + 1], ms, 55)
  end)
end

return M
