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

-- Set 'winhighlight' only when it changes (setting it redraws the window).
local last_winhl = {}
function M.winhl(win, value)
  if last_winhl[win] == value then return end
  vim.wo[win].winhighlight = value
  last_winhl[win] = value
end

vim.api.nvim_create_autocmd('WinClosed', { callback = function(a)
  local w = tonumber(a.match)
  if w then last_cfg[w], last_winhl[w] = nil, nil end
end })

return M
