-- FIGlet / TOIlet fonts (the .flf / .tlf files that ship with pyfiglet, MIT;
-- copied into .deps/fonts by deps.sh) rendered in Lua, so a banner needs no
-- process. Layout is FIGlet's "fitting": letters slide together until they
-- touch, never overlapping ink.

local M = { cache = {} }

M.SIZES = {
  small = { 'calvin_s', 'future', 'pagga', 'emboss', 'smblock', 'cybermedium', 'small_shadow', 'bulbhead' },
  medium = { 'ansi_shadow', 'ansi_regular', 'elite', 'slant', 'doom', 'speed', 'graffiti', 'sub-zero', 'rectangles' },
  large = { 'delta_corps_priest_1', 'dos_rebel', 'bloody', 'electronic', 'big_money-ne', '3d-ascii', 'fire_font-k' },
}

function M.dir() return require('up').root .. '/.deps/fonts' end

local function chars(s) return vim.fn.split(s, '\\zs') end

-- Load a font: { height, hardblank, glyphs = { [byte] = { rows of char arrays } } }
function M.font(name)
  if M.cache[name] ~= nil then return M.cache[name] or nil end
  local path
  for _, ext in ipairs({ '.flf', '.tlf' }) do
    if vim.uv.fs_stat(M.dir() .. '/' .. name .. ext) then path = M.dir() .. '/' .. name .. ext break end
  end
  local f = path and io.open(path, 'rb')
  if not f then M.cache[name] = false; return nil end
  local lines = {}
  for l in f:lines() do lines[#lines + 1] = (l:gsub('\r$', '')) end
  f:close()
  local head = lines[1] or ''
  local sig, hard = head:match('^([ft]lf2a)(.)')
  if not sig then M.cache[name] = false; return nil end
  local nums = {}
  for n in head:sub(7):gmatch('%-?%d+') do nums[#nums + 1] = tonumber(n) end
  local height, comments = nums[1], nums[5] or 0
  -- horizontal layout: full width, or letters slide together until they touch
  -- (we use "fitting" for both fitting and smushing fonts)
  local full = nums[7]
  local fit = (nums[4] or -1) >= 0
  if full then fit = math.floor(full / 64) % 4 ~= 0 end -- bit 64 fitting, bit 128 smushing
  local font = { height = height, hardblank = hard, glyphs = {}, fit = fit }
  local i = 2 + comments
  for code = 32, 126 do
    local rows = {}
    for r = 1, height do
      local l = lines[i] or ''
      i = i + 1
      local mark = l:sub(-1)
      l = l:gsub(vim.pesc(mark) .. '+$', '')
      rows[r] = chars(l)
    end
    local w = 0
    for _, r in ipairs(rows) do w = math.max(w, #r) end
    for _, r in ipairs(rows) do for c = #r + 1, w do r[c] = ' ' end end
    font.glyphs[code] = rows
  end
  M.cache[name] = font
  return font
end

local function lead(row)
  for c, ch in ipairs(row) do if ch ~= ' ' then return c - 1 end end
  return #row
end
local function trail(row)
  for c = #row, 1, -1 do if row[c] ~= ' ' then return #row - c end end
  return #row
end

-- Does the font draw every (non-space) character of text? Some lack digits.
function M.covers(text, name)
  local font = M.font(name)
  if not font then return false end
  for _, ch in ipairs(chars(text)) do
    if ch ~= ' ' then
      local g = #ch == 1 and font.glyphs[ch:byte()]
      if not g then return false end
      local ink = false
      for _, row in ipairs(g) do for _, x in ipairs(row) do if x ~= ' ' and x ~= font.hardblank then ink = true break end end end
      if not ink then return false end
    end
  end
  return true
end

-- Render text -> list of lines (nil if the font is missing).
function M.render(text, name)
  local font = M.font(name)
  if not font then return nil end
  local out = {}
  for r = 1, font.height do out[r] = {} end
  local width = 0
  for _, ch in ipairs(chars(text)) do
    local g = font.glyphs[ch:byte()] or font.glyphs[63] -- '?'
    if #ch > 1 then g = font.glyphs[63] end
    local gw = #g[1]
    -- fitting: overlap as far as blank space allows in every row
    local k = gw
    for r = 1, font.height do
      k = math.min(k, trail(out[r]) + lead(g[r]))
    end
    if width == 0 or not font.fit then k = 0 end
    k = math.min(k, width)
    local start = width - k
    for r = 1, font.height do
      local row = out[r]
      for c = 1, gw do
        local col = start + c
        local cur, new = row[col], g[r][c]
        if cur == nil or cur == ' ' then row[col] = new elseif new ~= ' ' then row[col] = new end
      end
      for c = #row + 1, start + gw do row[c] = ' ' end
    end
    width = start + gw
  end
  local lines = {}
  for r = 1, font.height do
    local s = table.concat(out[r]):gsub(vim.pesc(font.hardblank), ' ')
    lines[r] = s
  end
  -- drop blank rows at the top and bottom
  while #lines > 0 and not lines[1]:find('%S') do table.remove(lines, 1) end
  while #lines > 0 and not lines[#lines]:find('%S') do table.remove(lines) end
  return lines
end

function M.width(lines)
  local w = 0
  for _, l in ipairs(lines) do w = math.max(w, vim.fn.strdisplaywidth(l)) end
  return w
end

-- A random font of a size class whose render fits in maxw (largest classes
-- first when size = 'any'). -> lines, font name; nil if nothing fits.
function M.fit(text, size, maxw, avoid)
  local classes = size == 'any' and { 'large', 'medium', 'small' } or { size }
  if size == 'large' then classes = { 'large', 'medium', 'small' } end
  if size == 'medium' then classes = { 'medium', 'small' } end
  for _, cls in ipairs(classes) do
    local pool = vim.deepcopy(M.SIZES[cls] or {})
    for i = #pool, 2, -1 do local j = math.random(i); pool[i], pool[j] = pool[j], pool[i] end
    for _, name in ipairs(pool) do
      if name ~= avoid and M.covers(text, name) then
        local lines = M.render(text, name)
        if lines and #lines > 0 and M.width(lines) <= maxw then return lines, name end
      end
    end
  end
  return nil
end

return M
