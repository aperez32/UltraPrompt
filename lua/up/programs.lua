-- Program windows: run any command in a floating terminal buffer (the donut,
-- or any other animated program).

local anim = require('up.anim')
local api = vim.api
local M = {}

-- opts: { width, height, row, col, title, zindex, cwd }
function M.open(cmd, opts)
  opts = opts or {}
  local w, h = opts.width or 44, opts.height or 22
  local row, col = opts.row, opts.col
  if not row then row, col = anim.center(w + 2, h + 2) end
  local buf = api.nvim_create_buf(false, true)
  local win = api.nvim_open_win(buf, false, {
    relative = 'editor', row = row, col = col, width = w, height = h,
    style = 'minimal', border = 'rounded', title = opts.title, title_pos = opts.title and 'center' or nil,
    zindex = opts.zindex or 150, focusable = false, noautocmd = true,
  })
  local p = { buf = buf, win = win }
  api.nvim_win_call(win, function()
    p.job = vim.fn.jobstart(cmd, {
      term = true, cwd = opts.cwd,
      on_exit = function(_, code) p.exit_code = code end,
    })
  end)
  function p.close()
    if p.job and p.job > 0 then pcall(vim.fn.jobstop, p.job) end
    anim.close_win(win)
    if api.nvim_buf_is_valid(buf) then pcall(api.nvim_buf_delete, buf, { force = true }) end
  end
  return p
end

-- a1k0n's original donut.c (built by scripts/deps.sh). It draws a fixed 80x22
-- frame and emits 23 newlines, so the window is 80x24 to avoid scrolling.
function M.donut(opts)
  local bin = require('up').root .. '/.deps/donut/donut'
  assert(vim.uv.fs_stat(bin), 'run scripts/deps.sh first')
  return M.open({ bin }, vim.tbl_extend('keep', opts or {}, { title = ' ◎ ', width = 80, height = 24 }))
end

return M
