-- Banners: big block-letter text in a top-level float that slams in, shakes,
-- cycles rainbow colors, then disappears.

local font = require('up.font')
local anim = require('up.anim')
local api = vim.api
local M = {}

local ns = api.nvim_create_namespace('up.banner')
M.RAINBOW = { '#ff0055', '#ff8800', '#ffee00', '#33ff66', '#00e5ff', '#6c5cff', '#ff33cc' }

local function define_hl()
  for i, c in ipairs(M.RAINBOW) do
    api.nvim_set_hl(0, 'UpBanner' .. i, { fg = c, bold = true })
    api.nvim_set_hl(0, 'UpBannerBorder' .. i, { fg = c, bg = '#0a0a12', bold = true })
  end
  api.nvim_set_hl(0, 'UpBannerBg', { bg = '#0a0a12', fg = '#ffffff' })
end
define_hl()
api.nvim_create_autocmd('ColorScheme', { callback = define_hl })

local current = nil

local function center_line(s, w)
  local pad = w - vim.fn.strdisplaywidth(s)
  local left = math.floor(pad / 2)
  return string.rep(' ', left) .. s .. string.rep(' ', pad - left)
end

-- Banners queue instead of wiping each other out: one shows at a time; the
-- next starts when it ends (most important tier first), shorter while others
-- wait; past MAX_QUEUE the least important waiting one is dropped.
-- opts.now = true shows immediately.
M.MAX_QUEUE = 5
local queue = {}
-- most important first (opts.tier, default 2), oldest first within a tier
local function take(pred_best)
  local best
  for i, q in ipairs(queue) do
    if not best or pred_best(q, queue[best]) then best = i end
  end
  return table.remove(queue, best)
end
local function tier(q) return q.opts.tier or 2 end
local function show_next()
  if current or #queue == 0 then return end
  local nxt = take(function(a, b) return tier(a) > tier(b) end)
  local o = vim.deepcopy(nxt.opts)
  if #queue > 0 then o.ms = math.min(o.ms or 1800, 1100) end -- hurry while others wait
  o.now = true
  M.show(nxt.text, o)
end
function M.queued() return #queue end

-- opts: { sub = 'smaller line', ms = 1800, shake = 8 (frames), sound = 'combo', tier = 2, now }
function M.show(text, opts)
  opts = opts or {}
  if current and not opts.now then
    table.insert(queue, { text = text, opts = opts })
    -- full: drop the least important (the oldest of those)
    while #queue > M.MAX_QUEUE do take(function(a, b) return tier(a) < tier(b) end) end
    return nil
  end
  if current then current.close() end

  local big = font.render(text)
  local lines = big
  if vim.fn.strdisplaywidth(big[1]) > vim.o.columns - 6 then lines = { text:upper() } end
  local nbig = #lines
  local w = 0
  for _, l in ipairs(lines) do w = math.max(w, vim.fn.strdisplaywidth(l)) end
  if opts.sub then w = math.max(w, vim.fn.strdisplaywidth(opts.sub)) end
  w = w + 4
  local body = {}
  for i, l in ipairs(lines) do body[i] = center_line(l, w) end
  if opts.sub then
    body[#body + 1] = ''
    body[#body + 1] = center_line(opts.sub, w)
  end

  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, body)
  local row, col = anim.center(w + 2, #body + 2)
  local win = api.nvim_open_win(buf, false, {
    relative = 'editor', row = row, col = col, width = w, height = #body,
    style = 'minimal', border = 'double', zindex = 250, focusable = false, noautocmd = true,
  })
  vim.wo[win].winhighlight = 'NormalFloat:UpBannerBg,FloatBorder:UpBannerBorder1'

  local h = { win = win, buf = buf, frames = 0 }
  local shake = opts.shake or 8
  local JIT = { { 0, -2 }, { 0, 2 }, { -1, 1 }, { 1, -1 }, { 0, -1 }, { 0, 1 } }
  local deadline = vim.uv.now() + (opts.ms or 1800)
  local loop
  function h.close()
    if loop then loop.stop() end
    anim.close_win(win)
    if api.nvim_buf_is_valid(buf) then api.nvim_buf_delete(buf, { force = true }) end
    if current == h then current = nil end
    vim.schedule(show_next)
  end
  loop = anim.every(50, function(frame)
    h.frames = frame
    if vim.uv.now() >= deadline or not api.nvim_win_is_valid(win) then h.close(); return false end
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    for i = 1, nbig do
      local hl = 'UpBanner' .. ((i + frame) % #M.RAINBOW + 1)
      api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { end_row = i - 1, end_col = #body[i], hl_group = hl })
    end
    vim.wo[win].winhighlight = 'NormalFloat:UpBannerBg,FloatBorder:UpBannerBorder' .. (frame % #M.RAINBOW + 1)
    local d = frame <= shake and JIT[frame % #JIT + 1] or { 0, 0 }
    api.nvim_win_set_config(win, { relative = 'editor', row = row + d[1], col = col + d[2] })
  end)
  if opts.sound then require('up.sound').play(opts.sound) end
  current = h
  return h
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
