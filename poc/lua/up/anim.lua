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

-- Centered float position for a w x h box.
function M.center(w, h)
  return math.max(0, math.floor((vim.o.lines - h) / 2) - 1), math.max(0, math.floor((vim.o.columns - w) / 2))
end

return M
