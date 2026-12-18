-- The wingman: an original cocky pilot who radios in, and their ship (Kenney
-- Space Kit, CC0) barrel-rolls across the screen, rendered donut-style.

local anim = require('up.anim')
local sound = require('up.sound')
local model3d = require('up.model3d')
local api = vim.api
local M = {}

api.nvim_set_hl(0, 'UpWing', { fg = '#7fdbff', bg = '#020814' })
api.nvim_set_hl(0, 'UpWingComm', { fg = '#ffdc00', bg = '#101010', bold = true })

M.LINES = { 'ROLL IT, ROOKIE!', 'SPIN TO WIN, HOTSHOT!', "BARREL'S ROLLED. YOU'RE WELCOME." }
M.VOICE = 'Ralph'
M.flying = 0 -- passes in the air right now

-- opts: { ms (duration of the pass), line, on_done, quiet }
function M.roll(opts)
  opts = opts or {}
  local line = opts.line or M.LINES[math.random(#M.LINES)]
  local dur = (opts.ms or 1600) / 1000
  local w, h = 46, 14
  local row = math.max(1, math.floor(vim.o.lines / 2) - 7)
  local x0, x1 = -w, vim.o.columns
  local r = { rolls = 0 }

  -- comm window: bottom left, like a radio call
  local cbuf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(cbuf, 0, -1, false, { ' ▶ WINGMAN: ' .. line .. ' ' })
  local cwin = api.nvim_open_win(cbuf, false, {
    relative = 'editor', row = vim.o.lines - 5, col = 2, width = #line + 15, height = 1,
    style = 'minimal', border = 'rounded', zindex = 230, focusable = false, noautocmd = true,
  })
  vim.wo[cwin].winhighlight = 'NormalFloat:UpWingComm,FloatBorder:UpWingComm'
  -- one voice at a time: when DAEMON or the psychic is talking, the wingman
  -- still flies by and shows the comm line, but keeps radio silence
  local talking = require('up.head').is_open() or require('up.psychic').is_open() or require('up.galaxy').is_open()
  M.flying = M.flying + 1
  if not opts.quiet and not talking then
    sound.play('zap')
    sound.say(line, { voice = M.VOICE, rate = 220 })
  end

  r.view = model3d.window({
    obj = model3d.models() .. '/spacekit/Models/OBJ format/craft_speederA.obj',
    w = w, h = h, zoom = 150, ms = 40, step = 6, row = row, col = 0, zindex = 220, hl = 'NormalFloat:UpWing',
    pose = function(t)
      local p = t / dur
      if p >= 1 then return false end
      r.rolls = r.rolls + 1
      -- fly left to right, two full rolls around the nose, slight arc
      return {
        az = 90, alt = 720 * p,
        col = math.floor(x0 + (x1 - x0) * p), row = row + math.floor(-3 * math.sin(p * math.pi)),
      }
    end,
    on_close = function()
      M.flying = M.flying - 1
      anim.after(600, function()
        anim.close_win(cwin)
        if api.nvim_buf_is_valid(cbuf) then pcall(api.nvim_buf_delete, cbuf, { force = true }) end
        if opts.on_done then opts.on_done(r) end
      end)
    end,
  })
  return r
end

return M
