-- A small floating picker in ULTRAPROMPT's colors. It is the app's
-- vim.ui.select, so the startup screen, Alt-n and :UpResume all use it.
--
--   ╭──── Start with which agent? ────╮
--   │ 1  Claude Code  · last used     │   j/k or arrows move, Enter picks,
--   │ 2  Codex                        │   1-9 pick directly, a click picks,
--   │ 3  ▶ Watch the demo             │   Esc or q cancels
--   ╰─────────────────────────────────╯
--
-- opts are vim.ui.select's (prompt, format_item) plus row: the screen row to
-- open at (default: centered).

local api = vim.api
local M = {}

local function define_hl()
  local set = function(n, o) api.nvim_set_hl(0, n, o) end
  set('UpMenu', { fg = '#d8e2ee', bg = '#10151c' })
  set('UpMenuBorder', { fg = '#22d3d0', bg = '#10151c' })
  set('UpMenuTitle', { fg = '#000000', bg = '#ffb000', bold = true })
  set('UpMenuSel', { fg = '#000000', bg = '#22d3d0', bold = true })
  set('UpMenuNum', { fg = '#5b6676', bg = '#10151c' })
end
define_hl()
api.nvim_create_autocmd('ColorScheme', { callback = define_hl })

local ns = api.nvim_create_namespace('up_menu')

function M.select(items, opts, on_choice)
  opts = opts or {}
  on_choice = on_choice or function() end
  if #items == 0 then return on_choice(nil, nil) end
  local fmt = opts.format_item or tostring
  local prompt = (opts.prompt or 'Pick one'):gsub(':%s*$', '')
  local lines = {}
  for i, it in ipairs(items) do
    lines[i] = string.format(' %s  %s ', i <= 9 and tostring(i) or ' ', fmt(it))
  end
  local w = api.nvim_strwidth(prompt) + 6
  for _, l in ipairs(lines) do w = math.max(w, api.nvim_strwidth(l) + 1) end
  w = math.min(w, vim.o.columns - 4)
  local h = math.min(#lines, vim.o.lines - 6)
  local row = opts.row or math.floor((vim.o.lines - h) / 2) - 1
  row = math.max(0, math.min(row, vim.o.lines - h - 4))

  -- where to come back to: the window you were in, typing into its terminal or not
  local from_win, was_term = api.nvim_get_current_win(), api.nvim_get_mode().mode == 't'
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = 'wipe'
  for i = 1, #lines do
    if i <= 9 then api.nvim_buf_set_extmark(buf, ns, i - 1, 1, { end_col = 2, hl_group = 'UpMenuNum' }) end
  end
  local win = api.nvim_open_win(buf, true, {
    relative = 'editor', row = row, col = math.floor((vim.o.columns - w) / 2), width = w, height = h,
    style = 'minimal', border = 'rounded', title = ' ' .. prompt .. ' ', title_pos = 'center', zindex = 250,
  })
  vim.wo[win].winhighlight = 'Normal:UpMenu,FloatBorder:UpMenuBorder,FloatTitle:UpMenuTitle,CursorLine:UpMenuSel'
  vim.wo[win].cursorline = true
  vim.cmd.stopinsert()

  local done = false
  local function finish(i)
    if done then return end
    done = true
    if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
    if api.nvim_win_is_valid(from_win) then
      api.nvim_set_current_win(from_win)
      if was_term and vim.bo[api.nvim_win_get_buf(from_win)].buftype == 'terminal' then vim.cmd.startinsert() end
    end
    vim.schedule(function() on_choice(i and items[i] or nil, i) end)
  end
  local function map(lhs, fn) vim.keymap.set('n', lhs, fn, { buffer = buf, nowait = true }) end
  local function move(d)
    local r = api.nvim_win_get_cursor(win)[1]
    api.nvim_win_set_cursor(win, { (r - 1 + d) % #items + 1, 0 })
  end
  for _, k in ipairs({ 'j', '<Down>', '<Tab>', '<C-n>' }) do map(k, function() move(1) end) end
  for _, k in ipairs({ 'k', '<Up>', '<S-Tab>', '<C-p>' }) do map(k, function() move(-1) end) end
  map('<CR>', function() finish(api.nvim_win_get_cursor(win)[1]) end)
  map('<LeftRelease>', function()
    local m = vim.fn.getmousepos()
    if m.winid == win then finish(m.line) else finish(nil) end
  end)
  for i = 1, math.min(9, #items) do map(tostring(i), function() finish(i) end) end
  for _, k in ipairs({ '<Esc>', 'q', '<C-c>' }) do map(k, function() finish(nil) end) end
  -- clicking or jumping elsewhere cancels
  api.nvim_create_autocmd('WinLeave', { buffer = buf, once = true, callback = function() vim.schedule(function() finish(nil) end) end })
  return win
end

return M
