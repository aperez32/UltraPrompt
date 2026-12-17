-- Telemetry dashboard: a float on the right with now / today / all-time
-- numbers, a per-tool table and sparklines. Toggle with :UpStats or <A-s>.

local stats = require('up.stats')
local anim = require('up.anim')
local api = vim.api
local M = {}

local ns = api.nvim_create_namespace('up.dashboard')
local W = 52
local SPARK = { '▁', '▂', '▃', '▄', '▅', '▆', '▇', '█' }

api.nvim_set_hl(0, 'UpDashBg', { fg = '#a9b6c8', bg = '#05080d' })
api.nvim_set_hl(0, 'UpDashHead', { fg = '#000000', bg = '#22d3d0', bold = true })
api.nvim_set_hl(0, 'UpDashSection', { fg = '#22d3d0', bold = true })
api.nvim_set_hl(0, 'UpDashNum', { fg = '#ffffff', bold = true })
api.nvim_set_hl(0, 'UpDashSpark', { fg = '#3dff8f' })
api.nvim_set_hl(0, 'UpDashBorder', { fg = '#127a80', bg = '#05080d' })

local function n(x)
  x = x or 0
  if x >= 1e6 then return string.format('%.1fM', x / 1e6) end
  if x >= 1e4 then return string.format('%.1fk', x / 1e3) end
  return tostring(math.floor(x + 0.5))
end
local function secs(ms)
  local s = (ms or 0) / 1000
  if s < 60 then return string.format('%.1fs', s) end
  if s < 3600 then return string.format('%dm%02ds', math.floor(s / 60), math.floor(s % 60)) end
  return string.format('%dh%02dm', math.floor(s / 3600), math.floor(s % 3600 / 60))
end
local function money(c) return string.format('$%.2f', c or 0) end
local function spark(series)
  local mx = 0
  for _, v in ipairs(series) do mx = math.max(mx, v) end
  local out = {}
  for i, v in ipairs(series) do out[i] = mx == 0 and '▁' or SPARK[math.max(1, math.ceil(v / mx * 8))] end
  return table.concat(out), mx
end
local function pct(a, b) return b > 0 and string.format('%d%%', math.floor(100 * a / b + 0.5)) or '–' end

local function section(lines, title)
  lines[#lines + 1] = ''
  lines[#lines + 1] = '─ ' .. title .. ' ' .. string.rep('─', W - 4 - vim.fn.strdisplaywidth(title))
end

local function bucket_lines(lines, b)
  local turns = math.max(1, b.turns)
  lines[#lines + 1] = string.format(' prompts %s · turns %s · avg turn %s · max %s', n(b.prompts), n(b.turns), secs(b.turn_ms / turns), secs(b.turn_max_ms))
  lines[#lines + 1] = string.format(' tools %s (✗ %s, %s) · avg %s', n(b.tools), n(b.tool_fail), pct(b.tool_fail, b.tools), secs(b.tool_ms / math.max(1, b.tools)))
  lines[#lines + 1] = string.format(' edits +%s −%s in %s files', n(b.added), n(b.removed), n(b.files))
  lines[#lines + 1] = string.format(' bash %s · tests %s (✓ %s ✗ %s)', n(b.bash), n(b.tests), n(b.tests_pass), n(b.tests_fail))
  local tokens = b.tok_in + b.tok_out + b.tok_cache_read + b.tok_cache_write
  lines[#lines + 1] = string.format(' tokens %s · cache hit %s · %s', n(tokens), pct(b.tok_cache_read, b.tok_in + b.tok_cache_read + b.tok_cache_write), money(b.cost))
  lines[#lines + 1] = string.format(' api %s · ttft %s · req %s · errors %s', n(b.api), secs(b.ttft_ms / math.max(1, b.api)), secs(b.api_ms / math.max(1, b.api)), n(b.api_errors))
  lines[#lines + 1] = string.format(' asked you %s× · waited %s · denied %s', n(b.perm_asks), secs(b.perm_wait_ms), n(b.perm_denied))
  lines[#lines + 1] = string.format(' subagents %s · compactions %s · commits %s · PRs %s', n(b.subagents), n(b.compactions), n(b.commits), n(b.prs))
end

function M.lines()
  local lines = { ' TELEMETRY' }
  -- now
  local busy, waiting, done = 0, 0, 0
  for _, s in pairs(stats.sessions) do
    if s.state == 'busy' then busy = busy + 1 elseif s.state == 'waiting' then waiting = waiting + 1 elseif s.state == 'done' then done = done + 1 end
  end
  section(lines, 'now')
  lines[#lines + 1] = string.format(' %d busy · %d need you · %d done · %d prompts/min', busy, waiting, done, stats.rate(60))
  section(lines, 'today')
  bucket_lines(lines, stats.today())
  -- tools table
  section(lines, 'tools today')
  local rows = {}
  for name, t in pairs(stats.today().by_tool) do rows[#rows + 1] = { name = name, t = t } end
  table.sort(rows, function(a, b) return a.t.n > b.t.n end)
  lines[#lines + 1] = string.format(' %-18s %6s %5s %8s %8s', 'tool', 'calls', 'fail', 'avg', 'max')
  for i = 1, math.min(10, #rows) do
    local r = rows[i]
    lines[#lines + 1] = string.format(' %-18s %6s %5s %8s %8s', r.name:sub(1, 18), n(r.t.n), n(r.t.fail), secs(r.t.ms / math.max(1, r.t.n)), secs(r.t.max_ms))
  end
  if #rows == 0 then lines[#lines + 1] = ' (no tool calls yet)' end
  -- sparklines
  section(lines, 'last 30 minutes')
  for _, f in ipairs({ 'prompts', 'tools', 'tokens', 'lines' }) do
    local sp, mx = spark(stats.series(f, 30))
    lines[#lines + 1] = string.format(' %-8s %s %s', f, sp, n(mx))
  end
  section(lines, 'all time')
  bucket_lines(lines, stats.store.alltime)
  return lines
end

local state = nil

function M.close()
  if not state then return end
  state.loop.stop()
  anim.close_win(state.win)
  if api.nvim_buf_is_valid(state.buf) then pcall(api.nvim_buf_delete, state.buf, { force = true }) end
  state = nil
end

function M.is_open() return state ~= nil end

function M.open()
  if state then return end
  local buf = api.nvim_create_buf(false, true)
  local h = math.max(10, vim.o.lines - 4)
  local win = api.nvim_open_win(buf, false, {
    relative = 'editor', row = 1, col = vim.o.columns - W - 2, width = W, height = h,
    style = 'minimal', border = 'rounded', zindex = 150, focusable = false, noautocmd = true,
  })
  vim.wo[win].winhighlight = 'NormalFloat:UpDashBg,FloatBorder:UpDashBorder'
  state = { buf = buf, win = win }
  state.loop = anim.every(1000, function()
    if not api.nvim_win_is_valid(win) then M.close(); return false end
    local lines = M.lines()
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    api.nvim_buf_set_extmark(buf, ns, 0, 0, { line_hl_group = 'UpDashHead' })
    for i, l in ipairs(lines) do
      if l:find('^─') then api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { end_col = #l, hl_group = 'UpDashSection' }) end
      local s = l:find('[▁▂▃▄▅▆▇█]')
      if s then api.nvim_buf_set_extmark(buf, ns, i - 1, s - 1, { end_col = #l, hl_group = 'UpDashSpark' }) end
    end
  end)
end

function M.toggle() if state then M.close() else M.open() end end

return M
