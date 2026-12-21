-- Tiny animation helpers: main-loop timers that are safe to stop twice.

local uv = vim.uv
local M = {}

-- Call fn(frame) every `ms` on the main loop until it returns false or the
-- returned handle is stopped.
function M.every(ms, fn)
  local timer = uv.new_timer()
  local h = { frame = 0, stopped = false }
  function h.stop()
    if h.stopped then return end
    h.stopped = true
    if not timer:is_closing() then timer:stop(); timer:close() end
  end
  timer:start(0, ms, vim.schedule_wrap(function()
    if h.stopped then return end
    h.frame = h.frame + 1
    local ok, res = pcall(fn, h.frame)
    if not ok then
      h.stop()
      vim.notify('ultraprompt animation error: ' .. tostring(res), vim.log.levels.ERROR)
    elseif res == false then
      h.stop()
    end
  end))
  return h
end

function M.after(ms, fn)
  local timer = uv.new_timer()
  timer:start(ms, 0, function()
    timer:close()
    vim.schedule(fn)
  end)
end

function M.close_win(win)
  if win and vim.api.nvim_win_is_valid(win) then pcall(vim.api.nvim_win_close, win, true) end
end

-- Split a UTF-8 string into characters (codepoints). Pure Lua: ~20x cheaper
-- than vim.fn.split(s, '\\zs'), which goes through Vimscript and a regex.
function M.chars(s)
  local t, n = {}, 0
  for ch in s:gmatch('[%z\1-\127\194-\244][\128-\191]*') do n = n + 1; t[n] = ch end
  return t
end

-- Centered float position for a w x h box.
function M.center(w, h)
  return math.max(0, math.floor((vim.o.lines - h) / 2) - 1), math.max(0, math.floor((vim.o.columns - w) / 2))
end

-- Move/resize a float only when its config really changes: every
-- nvim_win_set_config redraws the float and what it covers, even when the
-- values are the same (animations call this every frame).
local last_cfg = {}
function M.place(win, cfg)
  local key = (cfg.row or '') .. ',' .. (cfg.col or '') .. ',' .. (cfg.width or '') .. ',' .. (cfg.height or '') .. ',' .. tostring(cfg.hide)
  if last_cfg[win] == key then return end
  vim.api.nvim_win_set_config(win, cfg)
  last_cfg[win] = key
end

-- ---- floats -------------------------------------------------------------------
--
-- Open every float with M.float and color it with M.winhl, never with
-- `style = 'minimal'` or 'winhighlight'. Both of those make Neovim create a
-- highlight namespace per window that it never frees, and it walks the whole
-- list on every redraw: after 5000 popups a redraw took 6x as long, until you
-- restarted. Here windows with the same colors share one namespace.

-- Neovim also colors every terminal window that way (StatusLineTerm, which is
-- just StatusLine), and a float inherits it from the window it is opened over.
vim.api.nvim_create_autocmd('TermOpen', { callback = function() vim.wo[0][0].winhighlight = '' end })

local MINIMAL = { -- what style = 'minimal' turns off
  number = false, relativenumber = false, cursorline = false, cursorcolumn = false, spell = false, list = false,
  foldcolumn = '0', signcolumn = 'auto', colorcolumn = '', statuscolumn = '', fillchars = 'eob: ', winhighlight = '',
}
local app_wide = {} -- floats that come along to whichever window you look at
-- Like nvim_open_win(buf, enter, cfg), for a bare window. It belongs to the
-- whole app, not to the window (tab page) it was opened in: see M.follow.
function M.float(buf, enter, cfg)
  local win = vim.api.nvim_open_win(buf, enter, cfg)
  if not enter then app_wide[win] = true end -- a menu has the keyboard: it stays where it is
  local wo = vim.wo[win][0]
  for opt, value in pairs(MINIMAL) do
    if wo[opt] ~= value then wo[opt] = value end
  end
  return win
end

-- You flipped to another window: bring what is on screen along. It is the same
-- float, so an animation carries on mid-frame and never notices.
function M.follow()
  local here = vim.api.nvim_get_current_tabpage()
  local wins = vim.tbl_keys(app_wide)
  table.sort(wins) -- oldest first: floats of one zindex stay in the order they were stacked
  for _, win in ipairs(wins) do
    if not vim.api.nvim_win_is_valid(win) then
      app_wide[win] = nil
    elseif vim.api.nvim_win_get_tabpage(win) ~= here then
      local cfg = vim.api.nvim_win_get_config(win)
      -- `win` names the tab page; row and col have to come with it
      pcall(vim.api.nvim_win_set_config, win, { relative = 'editor', win = vim.api.nvim_get_current_win(), row = cfg.row, col = cfg.col })
    end
  end
end

-- Color a window: 'Group:UpGroup,Group2:UpGroup2', as in 'winhighlight'
-- (floats: NormalFloat, not Normal). Does nothing when it has them already,
-- since setting them redraws the window.
local color_ns, last_winhl = {}, {}
function M.winhl(win, value)
  if last_winhl[win] == value then return end
  local ns = color_ns[value]
  if not ns then
    ns = vim.api.nvim_create_namespace('up.colors:' .. value)
    for from, to in value:gmatch('([^:,]+):([^:,]+)') do vim.api.nvim_set_hl(ns, from, { link = to }) end
    color_ns[value] = ns
  end
  vim.api.nvim_win_set_hl_ns(win, ns)
  last_winhl[win] = value
end

vim.api.nvim_create_autocmd('WinClosed', { callback = function(a)
  local w = tonumber(a.match)
  if w then last_cfg[w], last_winhl[w], app_wide[w] = nil, nil, nil end
end })

return M
