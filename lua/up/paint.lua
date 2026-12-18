-- Painted decorations for animated buffers: highlight spans and overlay
-- characters, drawn by a decoration provider as ephemeral extmarks while the
-- screen redraws.
--
-- Animations used to clear a namespace and set hundreds of real extmarks
-- every frame (sidebar cards, slots, particles, banners, DAEMON). Real
-- extmarks live in a tree that is rebuilt on every clear and set; ephemeral
-- ones cost nothing until a line is drawn, and only for visible lines.
--
--   paint.set(buf, hls, virt)
--     hls:  { { row0, col_start, col_end (-1: end of line), hl_group, priority? }, ... }
--     virt: { { row0, win_col, text, hl_group }, ... } overlay characters
--   paint.get(buf) -> hls, virt (as given; for tests)
--   paint.clear(buf)

local api = vim.api
local M = {}

local ns = api.nvim_create_namespace('up.paint')
M.ns = ns
local bufs = {} -- buf -> { rows = { [row0] = { spans } }, vrows = { [row0] = { virt } }, hls, virt }

api.nvim_set_decoration_provider(ns, {
  on_win = function(_, _, buf) return bufs[buf] ~= nil end,
  on_line = function(_, _, buf, row)
    local b = bufs[buf]
    if not b then return end
    local spans = b.rows[row]
    if spans then
      for i = 1, #spans do
        local s = spans[i]
        if s[3] < 0 then -- to the end of the line
          pcall(api.nvim_buf_set_extmark, buf, ns, row, s[2], { end_row = row + 1, end_col = 0, hl_group = s[4], priority = s[5], ephemeral = true })
        else
          pcall(api.nvim_buf_set_extmark, buf, ns, row, s[2], { end_col = s[3], hl_group = s[4], priority = s[5], ephemeral = true })
        end
      end
    end
    local virt = b.vrows[row]
    if virt then
      for i = 1, #virt do
        local v = virt[i]
        pcall(api.nvim_buf_set_extmark, buf, ns, row, 0, { virt_text = { { v[3], v[4] } }, virt_text_pos = 'overlay', virt_text_win_col = v[2], ephemeral = true })
      end
    end
  end,
})

-- group by row, with one string per row to tell which rows changed
local function by_row(list, sigs)
  local rows = {}
  for _, x in ipairs(list or {}) do
    local r = rows[x[1]]
    if not r then r = {}; rows[x[1]] = r end
    r[#r + 1] = x
  end
  for row, xs in pairs(rows) do
    local parts = {}
    for i, x in ipairs(xs) do parts[i] = table.concat(x, ',', 2) end
    sigs[row] = (sigs[row] or '') .. table.concat(parts, ';') .. '|'
  end
  return rows
end

-- Redraw only the rows whose decorations changed: one range per frame
-- (from the first changed row to the last; each call has a fixed cost).
local function redraw_rows(buf, old, new)
  local lo, hi
  for r, sg in pairs(new) do
    if old[r] ~= sg then lo, hi = math.min(lo or r, r), math.max(hi or r, r) end
  end
  for r in pairs(old) do
    if new[r] == nil then lo, hi = math.min(lo or r, r), math.max(hi or r, r) end
  end
  if lo then api.nvim__redraw({ buf = buf, range = { lo, hi + 1 } }) end
end

function M.set(buf, hls, virt)
  if not api.nvim_buf_is_valid(buf) then bufs[buf] = nil; return end
  local old = bufs[buf]
  if not old then
    -- forget the buffer when it goes away
    api.nvim_buf_attach(buf, false, { on_detach = function() bufs[buf] = nil end })
  end
  local sigs = {}
  local b = { rows = by_row(hls, sigs), vrows = by_row(virt, sigs), hls = hls or {}, virt = virt or {}, sigs = sigs }
  bufs[buf] = b
  -- the text may not have changed: have the changed rows drawn again
  redraw_rows(buf, old and old.sigs or {}, sigs)
end

function M.get(buf)
  local b = bufs[buf]
  if not b then return {}, {} end
  return b.hls, b.virt
end

function M.clear(buf)
  if bufs[buf] then
    local old = bufs[buf]
    bufs[buf] = nil
    if api.nvim_buf_is_valid(buf) then redraw_rows(buf, old.sigs, {}) end
  end
end

return M
