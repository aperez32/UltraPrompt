-- DAEMON: a face emerging from the dark, looming over you, eyes glowing.
--
--   face     MediaPipe's canonical face mesh (tools/make_face.py), posed to
--            loom over you (head pitched down, frowning brow, heavy lids),
--            rendered donut-style by 3d-ascii-viewer from slightly below;
--            the jaw really opens while it talks
--   glow     the real eye openings and the open mouth light up from inside:
--            their cells (projected with the viewer's own camera math) are
--            redrawn with bright shading characters in amber, spilling a
--            little amber onto the skin around them
--   light    a patched 3d-ascii-viewer lights it from above (see deps.sh) so
--            the brow shadows the eyes; a vignette sinks the edges into dark
--   current  neon circuit traces branch out from behind the head to the edges,
--            flickering like live current, pulses racing outward (wilder
--            while it speaks)

local sound = require('up.sound')
local model3d = require('up.model3d')
local api = vim.api
local M = {}

local ns = api.nvim_create_namespace('up.head')
local W, H, ZOOM, CAPTION_ROWS = 96, 40, 1.0, 3 -- resized to the screen in speak()
local LIGHT = '0,-1,-0.6' -- from above and in front: brow shadows the eyes
local ASPECT = 1.8 -- 3d-ascii-viewer's default character aspect ratio

local PAL = {
  bg = '#020308',
  face = { '#05070c', '#070a11', '#0a0e17', '#0e1420', '#141b2b', '#1e2839', '#2d3a50', '#46566f', '#6b7d96', '#9cadc2', '#d0dbe8', '#ffffff' },
  border = '#0f3a44',
  current = { '#0d4a54', '#1aa3b0', '#3ff2ff', '#c8feff', '#ffffff' }, -- dim, idle, surge, pulse, spark
  glow = { '#5a3300', '#a86200', '#ff9d00', '#ffd27a', '#fff4d6' }, -- spill .. core
  text = '#9fe8e2',
}

local function define_hl()
  local bg = PAL.bg
  for i, c in ipairs(PAL.face) do api.nvim_set_hl(0, 'UpFace' .. i, { fg = c, bg = bg }) end
  api.nvim_set_hl(0, 'UpHeadBg', { fg = PAL.face[6], bg = bg })
  for i, c in ipairs(PAL.glow) do api.nvim_set_hl(0, 'UpGlow' .. i, { fg = c, bg = bg, bold = i >= 4 }) end
  for i, c in ipairs(PAL.current) do api.nvim_set_hl(0, 'UpCurrent' .. i, { fg = c, bg = bg, bold = i >= 4 }) end
  api.nvim_set_hl(0, 'UpHeadText', { fg = PAL.text, bg = bg, italic = true })
  api.nvim_set_hl(0, 'UpHeadBorder', { fg = PAL.border, bg = bg })
  api.nvim_set_hl(0, 'UpHeadTitle', { fg = PAL.glow[3], bg = bg, bold = true })
end
define_hl()
api.nvim_create_autocmd('ColorScheme', { callback = define_hl })

local LUM = {}
for i = 1, #model3d.CHARS do LUM[model3d.CHARS:sub(i, i)] = i end

local meta
local function face_meta()
  if not meta then
    local f = assert(io.open(model3d.models() .. '/face.json'))
    meta = vim.json.decode(f:read('*a'))
    f:close()
  end
  return meta
end

-- 3d-ascii-viewer's camera (src/viewer.c): rotate_y(az), rotate_x(-alt), then
-- the logical surface fitted to the model's xz radius and the char aspect.
local function projector(xz_rad, az, alt)
  local ca, sa = math.cos(math.rad(az)), math.sin(math.rad(az))
  local cl, sl = math.cos(math.rad(-alt)), math.sin(math.rad(-alt))
  local rel = W / (H * ASPECT)
  local lx, ly = rel, 1
  if rel < xz_rad then lx, ly = xz_rad, xz_rad / rel end
  return function(p)
    local x = p[1] * ca - p[3] * sa
    local z = p[1] * sa + p[3] * ca
    local y = p[2] * cl - z * sl
    z = p[2] * sl + z * cl
    local fx, fy = (0.5 * lx + 0.5 * x * ZOOM) * W / lx, (0.5 * ly - 0.5 * y * ZOOM) * H / ly
    return math.floor(fx) + 1, math.floor(fy) + 1, z, fx, fy
  end, 0.5 * ZOOM * W / lx, 0.5 * ZOOM * H / ly -- face radius in cells (x, y)
end

-- Circuit traces, generated once per appearance: from just behind the face
-- edge outward in one of 8 directions, straight runs alternating with
-- 45-degree jogs, with an occasional short branch.
local DIRS = { { 1, 0 }, { 1, -1 }, { 0, -1 }, { -1, -1 }, { -1, 0 }, { -1, 1 }, { 0, 1 }, { 1, 1 } }
local function make_traces()
  -- angles (radians, 0 = right, counter-clockwise): mostly sides and the upper
  -- diagonals, like current bursting out from behind the head
  local angles = { 0.05, 0.3, 0.6, 0.95, 1.3, 1.85, 2.2, 2.55, 2.85, 3.1, 3.45, 5.95, 5.6 }
  local traces = {}
  for _, th in ipairs(angles) do
    th = th + (math.random() - 0.5) * 0.15
    local d = math.floor((th / (2 * math.pi)) * 8 + 0.5) % 8 + 1
    local segs, k = {}, 0
    for _ = 1, 30 do
      k = k + 1
      if k % 2 == 1 then segs[#segs + 1] = { dir = d, len = math.random(4, 11) }
      else segs[#segs + 1] = { dir = (d - 1 + (math.random() < 0.5 and 1 or -1)) % 8 + 1, len = math.random(2, 4) } end
    end
    local branch = math.random() < 0.6 and { at = math.random(8, 20), dir = (d - 1 + (math.random() < 0.5 and 1 or -1)) % 8 + 1, len = math.random(4, 9) } or nil
    traces[#traces + 1] = { th = th, segs = segs, branch = branch, pulses = {}, flicker = 1 }
  end
  return traces
end

local function glyph(v) return v[2] == 0 and '─' or v[1] == 0 and '│' or (v[1] == v[2] and '╲' or '╱') end

local function trace_points(tr, cx, cy, rx, ry)
  local pts = {}
  local x = cx + math.cos(tr.th) * rx * 0.8
  local y = cy - math.sin(tr.th) * ry * 0.8
  for _, sg in ipairs(tr.segs) do
    local v = DIRS[sg.dir]
    for _ = 1, sg.len do
      x, y = x + v[1], y + v[2]
      pts[#pts + 1] = { math.floor(x + 0.5), math.floor(y + 0.5), glyph(v) }
      if x < 1 or x > W or y < 1 or y > H then return pts end
      if tr.branch and #pts == tr.branch.at then
        local bx, by, bv = x, y, DIRS[tr.branch.dir]
        for _ = 1, tr.branch.len do
          bx, by = bx + bv[1], by + bv[2]
          pts[#pts + 1] = { math.floor(bx + 0.5), math.floor(by + 0.5), glyph(bv), branch = true }
        end
      end
    end
  end
  return pts
end

local state = nil
function M.is_open() return state ~= nil end

local function compose(s, lines, pose, now)
  local t = (now - s.t0) / 1000
  local m = face_meta()[tostring(pose.talk)]
  local proj, rx, ry = projector(m.xz_rad, pose.az, pose.alt)
  local cx, cy = proj({ 0, 0, 0 })
  local grid, hls = {}, {}
  local total = H + CAPTION_ROWS
  for r = 1, total do
    grid[r], hls[r] = {}, {}
    for c = 1, W do grid[r][c], hls[r][c] = ' ', nil end
  end
  local function put(c, r, ch, hl)
    if r >= 1 and r <= H and c >= 1 and c <= W then grid[r][c], hls[r][c] = ch, hl end
  end

  -- current: traces flicker like live wires, pulses race outward
  for _, tr in ipairs(s.traces) do
    local pts = trace_points(tr, cx, cy, rx, ry)
    if math.random() < (s.speaking and 0.3 or 0.05) then table.insert(tr.pulses, 1) end
    -- flicker: most frames steady, sometimes a surge or a brownout
    local f = math.random()
    tr.flicker = f < (s.speaking and 0.12 or 0.04) and 2 or f > 0.93 and 0 or 1
    local lit = {}
    for i = #tr.pulses, 1, -1 do
      tr.pulses[i] = tr.pulses[i] + 3
      local h = tr.pulses[i]
      if h > #pts + 4 then table.remove(tr.pulses, i)
      else lit[h], lit[h - 1], lit[h - 2], lit[h - 3], lit[h - 4] = 5, 4, 3, 3, 2 end
    end
    for i, p in ipairs(pts) do
      local lv = lit[i] or (tr.flicker == 2 and 3 or tr.flicker == 0 and 1 or (p.branch and 1 or 2))
      put(p[1], p[2], p[3], 'UpCurrent' .. lv)
    end
  end

  -- the face itself (overwrites the background where it is drawn)
  for r = 1, H do
    local l = lines[r] or ''
    for c = 1, math.min(W, #l) do
      local ch = l:sub(c, c)
      if LUM[ch] then
        -- vignette: the face emerges from darkness, edges sink back into it
        local ex, ey = (c - cx) / rx, (r - (cy + 0.12 * ry)) / (ry * 1.05)
        local fade = math.max(0, math.min(1, (math.sqrt(ex * ex + ey * ey) - 0.5) / 0.5))
        local lv = math.floor(LUM[ch] - fade * 9 + 0.5)
        if lv >= 1 then
          grid[r][c], hls[r][c] = model3d.CHARS:sub(lv, lv), 'UpFace' .. lv
        end
      end
    end
  end

  -- glow from inside the eye openings and the open mouth
  local function inside(px, py, poly)
    local hit, j = false, #poly
    for i = 1, #poly do
      local xi, yi, xj, yj = poly[i][1], poly[i][2], poly[j][1], poly[j][2]
      if (yi > py) ~= (yj > py) and px < (xj - xi) * (py - yi) / (yj - yi) + xi then hit = not hit end
      j = i
    end
    return hit
  end
  local function glow(points3d, level, min_w)
    local poly, sx, sy = {}, 0, 0
    for i, p in ipairs(points3d) do
      local _, _, _, fx, fy = proj(p)
      poly[i] = { fx, fy }
      sx, sy = sx + fx, sy + fy
    end
    local gx, gy = sx / #poly, sy / #poly
    local x0, x1, y0, y1 = math.huge, -math.huge, math.huge, -math.huge
    for _, q in ipairs(poly) do
      x0, x1, y0, y1 = math.min(x0, q[1]), math.max(x1, q[1]), math.min(y0, q[2]), math.max(y1, q[2])
    end
    local lit = {}
    for r = math.floor(y0) + 1, math.floor(y1) + 1 do
      for c = math.floor(x0) + 1, math.floor(x1) + 1 do
        if inside(c - 0.5, r - 0.5, poly) then lit[#lit + 1] = { c, r } end
      end
    end
    if min_w then
      -- widen narrow openings into an even almond around their center
      local half_w = math.max(min_w / 2, (x1 - x0) / 2)
      for c = math.floor(gx - half_w) + 1, math.floor(gx + half_w) + 1 do
        local d = math.abs((c - 0.5) - gx) / half_w
        lit[#lit + 1] = { c, math.floor(gy) + 1 }
        if d < 0.5 then lit[#lit + 1] = { c, math.floor(gy) } end
      end
    end
    if #lit == 0 then lit[1] = { math.floor(gx) + 1, math.floor(gy) + 1 } end
    -- spill: tint the skin around the opening (keep its shading characters)
    for _, cell in ipairs(lit) do
      for dr = -1, 1 do
        for dc = -2, 2 do
          local r, c = cell[2] + dr, cell[1] + dc
          if hls[r] and hls[r][c] and hls[r][c]:find('UpFace') then hls[r][c] = 'UpGlow1' end
        end
      end
    end
    -- core: bright characters, hottest in the middle
    local half = math.max(0.5, (x1 - x0) / 2)
    for _, cell in ipairs(lit) do
      local d = math.abs((cell[1] - 0.5) - gx) / half
      local k = math.max(1, math.min(5, math.floor(level * (1.25 - d) * 5 + 0.5)))
      put(cell[1], cell[2], model3d.CHARS:sub(7 + k, 7 + k), 'UpGlow' .. k)
    end
  end
  local blink = (now % 4300) < 120
  if not blink then
    local eyes = s.speaking and (0.85 + math.random() * 0.15) or 0.8
    glow(m.eyes[1], eyes, 6)
    glow(m.eyes[2], eyes, 6)
  end
  if pose.talk > 0 then glow(m.mouth, 0.55 + 0.25 * pose.talk + math.random() * 0.2) end

  -- caption below the scene, typewriter while speaking
  local chars = s.speaking and math.floor((now - s.t0) / 62) or math.huge
  local shown = 0
  for i, cap in ipairs(s.caption) do
    if i > CAPTION_ROWS then break end
    local take = math.max(0, math.min(#cap, chars - shown))
    shown = shown + take
    local text = ' ' .. cap:sub(1, take)
    for c = 1, W do grid[H + i][c] = text:sub(c, c) ~= '' and text:sub(c, c) or ' '; hls[H + i][c] = 'UpHeadText' end
  end

  -- grid -> strings + highlight runs
  local out, marks = {}, {}
  for r = 1, total do
    local parts, byte, run_hl, run_start = {}, 0, nil, 0
    for c = 1, W do
      local hl = hls[r][c]
      if hl ~= run_hl then
        if run_hl then marks[#marks + 1] = { r - 1, run_start, byte, run_hl } end
        run_hl, run_start = hl, byte
      end
      parts[c] = grid[r][c]
      byte = byte + #grid[r][c]
    end
    if run_hl then marks[#marks + 1] = { r - 1, run_start, byte, run_hl } end
    out[r] = table.concat(parts)
  end
  return out, marks
end

local function wrap(text, w)
  local lines, cur = {}, ''
  for word in text:gmatch('%S+') do
    if #cur + #word + 1 > w then lines[#lines + 1] = cur; cur = word
    else cur = cur == '' and word or (cur .. ' ' .. word) end
  end
  if cur ~= '' then lines[#lines + 1] = cur end
  return lines
end

-- opts: { out (render speech to a file instead of playing it), on_done }
function M.speak(text, opts)
  opts = opts or {}
  M.close()
  local dir = model3d.models()
  local s = { speaking = true, talk = {}, caption = wrap(text, W - 2), t0 = vim.uv.now(), frames = 0, traces = make_traces() }
  state = s
  local pose
  W = math.min(96, vim.o.columns - 4)
  H = math.min(40, vim.o.lines - CAPTION_ROWS - 5)
  s.caption = wrap(text, W - 2)
  s.view = model3d.window({
    obj = dir .. '/face_t0.obj', w = W, h = H, win_h = H + CAPTION_ROWS, zoom = ZOOM * 100, ms = 70, light = LIGHT,
    row = math.max(0, math.floor((vim.o.lines - H - CAPTION_ROWS) / 2) - 2), col = math.floor((vim.o.columns - W) / 2) - 1, zindex = 200,
    border = 'rounded', title = ' D·A·E·M·O·N ', hl = 'NormalFloat:UpHeadBg,FloatBorder:UpHeadBorder,FloatTitle:UpHeadTitle',
    pose = function(t)
      if not s.speaking and vim.uv.now() - (s.done_at or 0) > 1800 then return false end
      local talk = s.speaking and math.random(0, 2) or 0
      s.talk[talk] = (s.talk[talk] or 0) + 1
      pose = { obj = string.format('%s/face_t%d.obj', dir, talk), talk = talk,
        az = 6 * math.sin(t * 0.45), alt = -12 + 2 * math.sin(t * 0.37) }
      return pose
    end,
    on_frame = function(lines)
      local out, marks = compose(s, lines, pose, vim.uv.now())
      s.frames = s.frames + 1
      s.marks = marks
      return out
    end,
    on_close = function() if state == s then state = nil end end,
  })
  s.buf, s.win = s.view.buf, s.view.win
  api.nvim_buf_attach(s.buf, false, {
    on_lines = function()
      vim.schedule(function()
        if not api.nvim_buf_is_valid(s.buf) or not s.marks then return end
        api.nvim_buf_clear_namespace(s.buf, ns, 0, -1)
        for _, mk in ipairs(s.marks) do
          pcall(api.nvim_buf_set_extmark, s.buf, ns, mk[1], mk[2], { end_col = mk[3], hl_group = mk[4] })
        end
      end)
    end,
  })

  sound.say(text, {
    out = opts.out,
    on_exit = function()
      if state ~= s then return end
      s.speaking = false
      s.done_at = vim.uv.now()
      if opts.on_done then opts.on_done(s) end
    end,
  })
  return s
end

function M.close()
  local s = state
  if not s then return end
  state = nil
  sound.stop_speech()
  s.view.close()
end

return M
