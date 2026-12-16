-- 3D models as donut-style ASCII, rendered by autopawn/3d-ascii-viewer
-- (`--snap <azimuth> <altitude>` prints one frame, ~10ms). We drive the camera
-- per frame, so any animation is just a function of time -> angles.

local uv = vim.uv
local api = vim.api
local M = {}

M.CHARS = '.,-~:;=!*#$@' -- donut.c's luminance ramp

function M.bin() return require('up').root .. '/.deps/3d-ascii-viewer/3d-ascii-viewer' end
function M.models() return require('up').root .. '/.deps/models' end

-- Strip the terminal setup codes ncurses prints even in --snap mode.
local function clean(out)
  out = out:gsub('\27%[[%d;?]*[%a]', ''):gsub('\27[()][%w]', ''):gsub('\27[=>]', ''):gsub('\r', '')
  local lines = vim.split(out, '\n', { plain = true })
  if lines[#lines] == '' then lines[#lines] = nil end
  return lines
end

-- Render one frame asynchronously; cb(lines) on the main loop.
-- opts: { w, h, az, alt, zoom, chars, light = 'x,y,z' (patched viewer, see deps.sh) }
function M.snap(obj, opts, cb)
  local stdout = uv.new_pipe(false)
  local chunks = {}
  local args = { '--snap', tostring(opts.az or 0), tostring(opts.alt or 0),
    '-w', tostring(opts.w), '-h', tostring(opts.h), '-z', tostring(opts.zoom or 100),
    '-c', opts.chars or M.CHARS, obj }
  local handle
  local env = { 'TERM=xterm-256color' }
  if opts.light then env[#env + 1] = 'ASCII_VIEWER_LIGHT=' .. opts.light end
  handle = uv.spawn(M.bin(), { args = args, stdio = { nil, stdout, nil }, env = env }, function()
    handle:close()
  end)
  if not handle then stdout:close(); return false end
  stdout:read_start(function(err, data)
    if data then chunks[#chunks + 1] = data return end
    stdout:close()
    local lines = clean(table.concat(chunks))
    vim.schedule(function() cb(lines) end)
  end)
  return true
end

-- A float that shows a model, re-rendered every `ms` with angles from
-- pose(t_seconds, frame) -> { az, alt, obj?, row?, col? }. Frames are never
-- queued: if a render is still running, that tick is skipped.
-- opts: { obj, w, h, win_h (window height if taller than the render), row, col,
--         zindex, border, title, hl, zoom, light, ms, pose, on_frame }
function M.window(opts)
  local buf = api.nvim_create_buf(false, true)
  local win = api.nvim_open_win(buf, false, {
    relative = 'editor', row = opts.row or 1, col = opts.col or 1, width = opts.w, height = opts.win_h or opts.h,
    style = 'minimal', border = opts.border or 'none', title = opts.title, title_pos = opts.title and 'center' or nil,
    zindex = opts.zindex or 180, focusable = false, noautocmd = true,
  })
  if opts.hl then vim.wo[win].winhighlight = opts.hl end
  local w = { buf = buf, win = win, frames = 0, busy = false }
  local t0 = uv.now()
  w.loop = require('up.anim').every(opts.ms or 66, function(frame)
    if not api.nvim_win_is_valid(win) then w.close(); return false end
    if w.busy then return end
    local pose = opts.pose((uv.now() - t0) / 1000, frame)
    if pose == false then w.close(); return false end
    if pose.row or pose.col then
      api.nvim_win_set_config(win, { relative = 'editor', row = pose.row or opts.row or 1, col = pose.col or opts.col or 1 })
    end
    w.busy = true
    M.snap(pose.obj or opts.obj, { w = opts.w, h = opts.h, az = pose.az, alt = pose.alt, zoom = opts.zoom, light = opts.light }, function(lines)
      w.busy = false
      if not api.nvim_buf_is_valid(buf) then return end
      if opts.on_frame then lines = opts.on_frame(lines, frame) or lines end
      api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      w.frames = w.frames + 1
    end)
  end)
  function w.close()
    w.loop.stop()
    require('up.anim').close_win(win)
    if api.nvim_buf_is_valid(buf) then pcall(api.nvim_buf_delete, buf, { force = true }) end
    if opts.on_close then opts.on_close() end
  end
  return w
end

return M
