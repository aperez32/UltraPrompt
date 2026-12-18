-- BREAKING NEWS: a red crawl along the bottom (above the status line) when an
-- agent in another window finishes, fails or needs you. Headlines that come
-- in while it runs join the crawl.

local api = vim.api
local M = { queue = {}, cps = 28 } -- characters per second

local function define_hl()
  api.nvim_set_hl(0, 'UpNews', { fg = '#ffffff', bg = '#b0001e', bold = true })
  api.nvim_set_hl(0, 'UpNewsLabel', { fg = '#000000', bg = '#ffd000', bold = true })
end
define_hl()
api.nvim_create_autocmd('ColorScheme', { callback = define_hl })

local LABEL = ' BREAKING NEWS '
local run -- { win, buf, text, t0 }

local function stop()
  if not run then return end
  if api.nvim_win_is_valid(run.win) then api.nvim_win_close(run.win, true) end
  run = nil
end
M.stop = stop

function M.running() return run ~= nil end

-- Add a headline (starts the crawl if it isn't running).
function M.push(headline)
  if run then
    run.text = run.text .. '   ✦   ' .. headline
    return
  end
  local width = vim.o.columns
  local row = vim.o.lines - vim.o.cmdheight - 2 -- just above the status line
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  local win = api.nvim_open_win(buf, false, { relative = 'editor', row = row, col = 0, width = width, height = 1,
    style = 'minimal', focusable = false, zindex = 240, noautocmd = true })
  vim.wo[win].winhighlight = 'Normal:UpNews'
  run = { win = win, buf = buf, text = headline, t0 = vim.uv.now() }
  require('up.sound').play('blip')
  local ns = api.nvim_create_namespace('up_news')
  require('up.anim').every(60, function()
    if not run or not api.nvim_win_is_valid(run.win) then run = nil; return false end
    local w = vim.o.columns
    local room = w - #LABEL
    -- the text enters from the right and leaves on the left
    local shift = math.floor((vim.uv.now() - run.t0) / 1000 * M.cps)
    local padded = string.rep(' ', room) .. run.text
    local chars = vim.fn.strchars(padded)
    if shift > chars then stop(); return false end
    local vis = vim.fn.strcharpart(padded, shift, room)
    vis = vis .. string.rep(' ', math.max(0, room - vim.fn.strdisplaywidth(vis)))
    api.nvim_buf_set_lines(run.buf, 0, -1, false, { LABEL .. vis })
    api.nvim_buf_clear_namespace(run.buf, ns, 0, -1)
    api.nvim_buf_set_extmark(run.buf, ns, 0, 0, { end_col = #LABEL, hl_group = 'UpNewsLabel' })
  end)
end

-- ---- headlines ---------------------------------------------------------------------

M.HEADLINES = {
  done = {
    '%s: agent finishes the job · experts baffled',
    '%s agent done · nobody was watching',
    'local agent completes task in %s · neighbours describe it as "quiet"',
    '%s: work finished · developer reportedly in another window',
    'shock in %s as agent ships something · investigation ongoing',
  },
  waiting = {
    '%s agent demands to speak to the developer',
    'standoff in %s: agent refuses to continue without you',
    '%s agent waiting for approval · sources say it is "fine"',
  },
  failed = {
    '%s: agent fails · blames the intern',
    '%s build collapses · investigators point to vibes',
    'disaster in %s · agent "did exactly what you asked"',
  },
}

-- A headline about window `name` for an event kind ('done'|'waiting'|'failed').
function M.headline(kind, name)
  local list = M.HEADLINES[kind]
  return string.format(list[math.random(#list)], name) .. ' · Alt-w'
end

return M
