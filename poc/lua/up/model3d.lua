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

-- Rendered frames, by every argument that shapes them. Each render is a whole
-- process (fork, exec, load the model, ncurses setup), so a frame is drawn
-- once and reused: animations sweep the same angles over and over.
-- The cache is kept on disk between runs (DAEMON shows up at level ups,
-- once in a while: without it every appearance renders from scratch).
M.frames, M.nframes, M.MAX_FRAMES = nil, 0, 1500
local dirty = false
local function cache_file() return vim.fn.stdpath('cache') .. '/ultraprompt/frames.json' end
-- frames go stale when the viewer is rebuilt (deps.sh): tie them to its build
local function stamp()
  local st = vim.uv.fs_stat(M.bin())
  return st and st.mtime.sec or 0
end
local function load_frames()
  if M.frames then return end
  M.frames, M.nframes = {}, 0
  local f = io.open(cache_file(), 'r')
  if not f then return end
  local ok, d = pcall(vim.json.decode, f:read('*a'))
  f:close()
  if ok and type(d) == 'table' and d.v == stamp() and type(d.frames) == 'table' then
    for k, v in pairs(d.frames) do M.frames[k] = v; M.nframes = M.nframes + 1 end
  end
end
function M.save_frames()
  if not dirty or not M.frames then return end
  dirty = false
  vim.fn.mkdir(vim.fn.fnamemodify(cache_file(), ':h'), 'p')
  local f = io.open(cache_file() .. '.tmp', 'w')
  if not f then return end
  f:write(vim.json.encode({ v = stamp(), frames = M.frames }))
  f:close()
  os.rename(cache_file() .. '.tmp', cache_file())
end
vim.api.nvim_create_autocmd('VimLeavePre', { callback = function() pcall(M.save_frames) end })

-- Render one frame; cb(lines) on the main loop (right away when cached).
-- opts: { w, h, az, alt, zoom, chars, light = 'x,y,z' (patched viewer, see deps.sh) }
function M.snap(obj, opts, cb)
  local key = table.concat({ obj, opts.az or 0, opts.alt or 0, opts.w, opts.h, opts.zoom or 100, opts.chars or '', opts.light or '' }, '|')
  load_frames()
  local hit = M.frames[key]
  if hit then cb(hit); return true end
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
    if #lines > 0 then
      if M.nframes >= M.MAX_FRAMES then M.frames, M.nframes = {}, 0 end
      M.frames[key], M.nframes = lines, M.nframes + 1
      dirty = true
    end
    vim.schedule(function() cb(lines) end)
  end)
  return true
end

-- A float that shows a model, re-rendered every `ms` with angles from
-- pose(t_seconds, frame) -> { az, alt, obj?, row?, col? }. Frames are never
-- queued: if a render is still running, that tick is skipped.
-- opts: { obj, w, h, win_h (window height if taller than the render), row, col,
--         zindex, border, title, hl, zoom, light, ms, pose, on_frame,
--         step (degrees: angles snap to it, so frames repeat and are cached) }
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
      require('up.anim').place(win, { relative = 'editor', row = pose.row or opts.row or 1, col = pose.col or opts.col or 1 })
    end
    local az, alt = pose.az, pose.alt
    if opts.step then
      local function q(a) return a and (math.floor(a / opts.step + 0.5) * opts.step) % 360 end
      az, alt = q(az), q(alt)
    end
    w.busy = true
    M.snap(pose.obj or opts.obj, { w = opts.w, h = opts.h, az = az, alt = alt, zoom = opts.zoom, light = opts.light }, function(lines)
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
