-- Left sidebar: one live card per session.
--
--   ╭ 1 alpha ──────── ⠹ 0:42 ╮   state: spinner+turn time / NEEDS YOU / DONE
--   │ ✎ Edit app.js    +12 −3 │   what it is doing right now (or did last)
--   │ 14 tools ✗1 · +88 −20   │   counters for this session
--   │ $0.042 · ctx ███░░ 41%  │   cost and context window
--   ╰─────────────────────────╯
--
-- Border color follows state; busy cards pulse, waiting cards blink.

local stats = require('up.stats')
local api = vim.api
local uv = vim.uv
local M = { width = 34, rows = {} }

local SPIN = { '⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏' }
local ICON = { Edit = '✎', MultiEdit = '✎', Write = '✚', NotebookEdit = '✎', Read = '◉', Bash = '$', Grep = '⌕',
  Glob = '⌕', WebFetch = '⇣', WebSearch = '⌕', Task = '◆', Agent = '◆', TodoWrite = '☐' }

local function define_hl()
  local set = function(n, o) api.nvim_set_hl(0, n, o) end
  set('UpCardIdle', { fg = '#3a4556' })
  set('UpCardBusyA', { fg = '#22d3d0' })
  set('UpCardBusyB', { fg = '#127a80' })
  set('UpCardWaitA', { fg = '#ff3b5c', bold = true })
  set('UpCardWaitB', { fg = '#5c1020' })
  set('UpCardDone', { fg = '#3dff8f', bold = true })
  set('UpCardError', { fg = '#ff3b5c' })
  set('UpCardExit', { fg = '#555555' })
  set('UpCardTitle', { fg = '#e8eef5', bold = true })
  set('UpCardTitleCur', { fg = '#000000', bg = '#ffb000', bold = true })
  set('UpCardText', { fg = '#a9b6c8' })
  set('UpCardDim', { fg = '#5b6676' })
  set('UpCardAdd', { fg = '#3dff8f' })
  set('UpCardDel', { fg = '#ff5c7a' })
  set('UpCardFail', { fg = '#ff5c7a', bold = true })
  set('UpCardCost', { fg = '#ffd27a' })
  set('UpSidebarHead', { fg = '#000000', bg = '#22d3d0', bold = true })
  set('UpSubHead', { fg = '#c792ea', bold = true })
  set('UpSubRun', { fg = '#22d3d0' })
  set('UpSubDone', { fg = '#2e9e62' })
  set('UpSubFail', { fg = '#ff5c7a' })
end
define_hl()
api.nvim_create_autocmd('ColorScheme', { callback = define_hl })

local dw = api.nvim_strwidth
local function fit(s, w)
  if dw(s) <= w then return s .. string.rep(' ', w - dw(s)) end
  return vim.fn.strcharpart(s, 0, math.max(0, w - 1)) .. '…'
end
local function clock(ms)
  local s = math.floor((ms or 0) / 1000)
  if s < 60 then return string.format('%ds', s) end
  return string.format('%d:%02d', math.floor(s / 60), s % 60)
end
local function money(c) return c < 1 and string.format('$%.3f', c) or string.format('$%.2f', c) end
local function bar(pct, w)
  local n = math.floor((pct or 0) / 100 * w + 0.5)
  return string.rep('█', n) .. string.rep('░', w - n)
end

-- Build one card: returns lines and highlight spans { row, col_start, col_end, hl }.
local function card(i, sess, rec, current, frame)
  local W = M.width - 2 -- inside the borders
  local state = rec and rec.state or 'idle'
  if sess.exited then state = 'exited' end
  local blink = frame % 6 < 3
  local border = ({
    idle = 'UpCardIdle', done = 'UpCardDone', error = 'UpCardError', exited = 'UpCardExit',
    busy = blink and 'UpCardBusyA' or 'UpCardBusyB', waiting = blink and 'UpCardWaitA' or 'UpCardWaitB',
  })[state] or 'UpCardIdle'

  local now = uv.now()
  local tag
  if state == 'busy' then tag = SPIN[frame % #SPIN + 1] .. ' ' .. clock(now - ((rec.turn and rec.turn.start) or now))
  elseif state == 'waiting' then tag = blink and '‼ NEEDS YOU' or '  NEEDS YOU'
  elseif state == 'done' then tag = '✓ DONE'
  elseif state == 'error' then tag = '✗ ERROR'
  elseif state == 'exited' then tag = '× exited'
  else tag = 'idle' end

  local title = string.format(' %d %s ', i, sess.name)
  local tagw = dw(tag) + 2
  local maxw = math.max(4, W - tagw - 1)
  if dw(title) > maxw then title = vim.fn.strcharpart(title, 0, maxw - 2) .. '… ' end
  local top = '╭' .. title .. string.rep('─', W - dw(title) - tagw) .. ' ' .. tag .. ' ╮'

  local b = rec and rec.b or stats.bucket()
  local act
  if rec and rec.tool then
    act = (ICON[rec.tool.name] or '•') .. ' ' .. rec.tool.name .. ' ' .. rec.tool.summary
    act = fit(act, W - 7) .. string.format('%6s', clock(now - rec.tool.start))
  elseif state == 'waiting' then
    act = '? wants ' .. (rec.waiting_for or 'your input')
  elseif rec and rec.last then
    local l = rec.last
    local d = l.diff and string.format('+%d −%d', l.diff.added, l.diff.removed) or (l.ok and '✓' or '✗')
    act = fit((ICON[l.name] or '•') .. ' ' .. l.name .. ' ' .. l.summary, W - dw(d) - 2) .. ' ' .. d
  else
    act = sess.exited and 'process exited' or '…'
  end
  local l2 = fit(' ' .. act, W)

  local counts = string.format(' %d tools', b.tools)
  local fails = b.tool_fail > 0 and string.format(' ✗%d', b.tool_fail) or ''
  local diff = string.format(' · +%d −%d', b.added, b.removed)
  local l3 = fit(counts .. fails .. diff, W)

  local ctx = rec and rec.ctx
  local l4 = ' ' .. money(b.cost)
  if ctx then l4 = l4 .. ' · ctx ' .. bar(ctx, 6) .. string.format(' %d%%', math.floor(ctx + 0.5)) end
  if rec and (rec.subagents_live or 0) > 0 then l4 = l4 .. ' · ◆' .. rec.subagents_live end
  l4 = fit(l4, W)

  local lines = { top, '│' .. l2 .. '│', '│' .. l3 .. '│', '│' .. l4 .. '│', '╰' .. string.rep('─', W) .. '╯' }
  local hl = {}
  for r = 1, #lines do hl[#hl + 1] = { r, 0, #lines[r], border } end
  -- inner text colors (byte offsets: borders are 3 bytes)
  local function span(r, from, text, group)
    local s = lines[r]:find(text, from, true)
    if s then hl[#hl + 1] = { r, s - 1, s - 1 + #text, group } end
  end
  hl[#hl + 1] = { 1, 3, 3 + #title, current and 'UpCardTitleCur' or 'UpCardTitle' }
  for r = 2, 4 do hl[#hl + 1] = { r, 3, #lines[r] - 3, 'UpCardText' } end
  span(3, 1, diff:sub(4), 'UpCardDim')
  if fails ~= '' then span(3, 1, fails:sub(2), 'UpCardFail') end
  span(4, 1, money(b.cost), 'UpCardCost')
  -- the number moving fastest in this session flashes
  local hot = require('up.movers').top(sess.id)
  if hot then
    local fl = require('up.movers').flash_hl(frame)
    local k = hot.key
    if k == 'tools' or k == 'tests' then span(3, 1, counts:sub(2), fl)
    elseif k == 'fails' and fails ~= '' then span(3, 1, fails:sub(2), fl)
    elseif k == 'lines' or k == 'files' then span(3, 1, diff:sub(4), fl)
    elseif k == 'cost' or k == 'tokens' or k == 'api' then span(4, 1, money(b.cost), fl)
    elseif k == 'ctx' and ctx then span(4, 1, 'ctx ' .. bar(ctx, 6), fl)
    elseif k == 'subagents' and (rec.subagents_live or 0) > 0 then span(4, 1, '◆' .. rec.subagents_live, fl)
    elseif k == 'wait' or k == 'prompts' then hl[#hl + 1] = { 1, #lines[1] - #tag - 4, #lines[1] - 4, fl }
    end
  end
  if rec and rec.last and rec.last.diff and not rec.tool then
    local add = '+' .. rec.last.diff.added
    span(2, 4, add, 'UpCardAdd')
    span(2, 4, '−' .. rec.last.diff.removed, 'UpCardDel')
  end
  return lines, hl
end

-- The session's subagents, under its card (nothing when it has none):
--    ▸ ◆ 3 subagents · 2 running          collapsed (Alt-e / click / Enter)
--    ▾ ◆ 3 subagents · 2 running          expanded:
--      ├ ⠹ Explore · map the code…  12s
--      └ ✓ general-purpose          41s
local function subagent_tree(sess, frame)
  local sub = require('up.subagents')
  local n, running = sub.counts(sess.id)
  if n == 0 then return {}, {} end
  local open = sub.is_open(sess.id)
  local head = string.format(' %s ◆ %d subagent%s', open and '▾' or '▸', n, n == 1 and '' or 's')
  if running > 0 then head = head .. ' · ' .. running .. ' running' end
  local lines, hl = { fit(head, M.width) }, {}
  hl[#hl + 1] = { 1, 0, #lines[1], 'UpSubHead' }
  if not open then return lines, hl end
  local now = uv.now()
  local list = sub.of(sess.id)
  for k, a in ipairs(list) do
    local icon = a.state == 'running' and SPIN[frame % #SPIN + 1] or a.state == 'failed' and '✗' or '✓'
    local t = clock((a.t1 or now) - a.t0)
    local what = a.type
    if a.desc and a.desc ~= '' then what = what .. ' · ' .. a.desc:gsub('%s+', ' ')
    elseif a.state == 'running' and a.last then what = what .. ' · ' .. a.last end
    local lead = '   ' .. (k == #list and '└' or '├') .. ' ' .. icon .. ' '
    local room = M.width - dw(lead) - dw(t) - 1
    local row = lead .. fit(what, room) .. ' ' .. t
    lines[#lines + 1] = row
    local group = a.state == 'running' and 'UpSubRun' or a.state == 'failed' and 'UpSubFail' or 'UpSubDone'
    hl[#hl + 1] = { #lines, 0, #row, 'UpCardText' }
    local s = #('   ' .. (k == #list and '└' or '├') .. ' ')
    hl[#hl + 1] = { #lines, s, s + #icon, group }
    hl[#hl + 1] = { #lines, #row - #t, #row, 'UpCardDim' }
  end
  return lines, hl
end

-- Which session a sidebar line belongs to (1-based buffer row; the card or
-- its subagent list). Used to expand by click / Enter.
function M.sid_at(row)
  local best, best_row
  for sid, r in pairs(M.rows) do
    if r < row and (not best_row or r > best_row) then best, best_row = sid, r end
  end
  return best
end

local function commas(x)
  local s = tostring(math.floor(x))
  while true do
    local k
    s, k = s:gsub('^(-?%d+)(%d%d%d)', '%1,%2')
    if k == 0 then return s end
  end
end
M.commas = commas

-- The combo meter under the header: lines + highlights (rows relative).
local function combo_block(frame)
  local combo = require('up.combo')
  if not combo.active() then return {}, {} end
  local st = combo.state
  local left = combo.left()
  local title = string.format(' COMBO ×%d', st.n)
  local score = commas(st.score) .. ' pts '
  local l1 = title .. string.rep(' ', M.width - dw(title) - dw(score)) .. score
  local secs = math.ceil(left * combo.TIMEOUT / 1000)
  local clock_s = string.format(' %d:%02d ', math.floor(secs / 60), secs % 60)
  local bw = M.width - 1 - dw(clock_s)
  local n = math.floor(left * bw + 0.5)
  local l2 = ' ' .. string.rep('█', n) .. string.rep('░', bw - n) .. clock_s
  local rain = require('up.banner').RAINBOW
  local hl = {
    { 1, 0, #title, 'UpSlotRain' .. (frame % #rain + 1) },
    { 1, #l1 - #score, #l1, 'UpPopGold' },
    { 2, 1, 1 + n * 3, left > 0.5 and 'UpPopGood' or (left > 0.2 and 'UpPopGold' or (frame % 4 < 2 and 'UpPopBad' or 'UpCardDim')) },
    { 2, 1 + n * 3, #l2, 'UpCardDim' },
  }
  return { l1, l2, '' }, hl
end

-- Level, title and XP bar under the header: lines + highlights (rows relative).
local function xp_block(frame)
  local xp = require('up.xp')
  local st = xp.state()
  local lv = string.format(' LV %d ', st.level)
  local l1 = fit(lv .. xp.title(st.level), M.width)
  local need = xp.need(st.level)
  local nums = string.format(' %s/%s', commas(st.xp), commas(need))
  local bw = M.width - 1 - dw(nums)
  local n = math.max(0, math.min(bw, math.floor(st.xp / need * bw + 0.5)))
  local l2 = ' ' .. string.rep('▰', n) .. string.rep('▱', bw - n) .. nums
  local now = uv.now()
  local leveled = xp.last_level and now - xp.last_level < 3000
  local gained = xp.last_gain and now - xp.last_gain < 600
  local rain = require('up.banner').RAINBOW
  local bar_hl = leveled and ('UpSlotRain' .. (frame % #rain + 1)) or (gained and 'UpPopGood' or 'UpPopGold')
  return { l1, l2 }, {
    { 1, 0, #lv, leveled and ('UpSlotRain' .. (frame % #rain + 1)) or 'UpCardTitleCur' },
    { 1, #lv, #l1, 'UpCardTitle' },
    { 2, 1, 1 + n * 3, bar_hl },
    { 2, 1 + n * 3, 1 + bw * 3, 'UpCardDim' },
    { 2, 1 + bw * 3, #l2, 'UpCardText' },
  }
end

function M.render(list, cur, buf)
  if not buf or not api.nvim_buf_is_valid(buf) then return end
  M.frame = (M.frame or 0) + 1
  local hot = require('up.movers').top('today')
  local label = hot and ('▲ ' .. hot.label .. ' ' .. hot.text) or nil
  local head = ' SESSIONS'
  if label then head = head .. string.rep(' ', math.max(1, M.width - dw(head) - dw(label) - 1)) .. label end
  local lines = { fit(head, M.width), '' }
  local hls = { { 1, 0, #lines[1], 'UpSidebarHead' } }
  if label then
    local s = lines[1]:find(label, 1, true)
    if s then hls[#hls + 1] = { 1, s - 1, s - 1 + #label, require('up.movers').flash_hl(M.frame + 1) } end
  end
  require('up.slots') -- defines the rainbow highlight groups
  require('up.juice')
  lines[#lines] = nil -- the blank line under the header: XP and combo go there
  local function append(block, bhl)
    local base = #lines
    for _, l in ipairs(block) do lines[#lines + 1] = l end
    for _, h in ipairs(bhl) do hls[#hls + 1] = { base + h[1], h[2], h[3], h[4] } end
    return base
  end
  local xb, xhl = xp_block(M.frame)
  M.xp_row = append(xb, xhl) + 1 -- the bar's row (0-based window row)
  local cb, chl = combo_block(M.frame)
  if #cb > 0 then M.combo_row = append(cb, chl) + 1 else M.combo_row = nil; lines[#lines + 1] = '' end
  M.rows = {}
  for i, sess in ipairs(list) do
    local cl, ch = card(i, sess, stats.sessions[sess.id], i == cur, M.frame)
    local base = #lines
    M.rows[sess.id] = base
    for _, l in ipairs(cl) do lines[#lines + 1] = l end
    for _, h in ipairs(ch) do hls[#hls + 1] = { base + h[1], h[2], h[3], h[4] } end
    local tl, th = subagent_tree(sess, M.frame)
    local tbase = #lines
    for _, l in ipairs(tl) do lines[#lines + 1] = l end
    for _, h in ipairs(th) do hls[#hls + 1] = { tbase + h[1], h[2], h[3], h[4] } end
  end
  -- Only touch the buffer when something visible changed: most renders
  -- (every event, every spinner tick) change nothing or only colors.
  local text = table.concat(lines, '\n')
  if text ~= M._text or buf ~= M._buf then
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    M._text, M._buf = text, buf
  end
  local spans, sig = {}, {}
  for i, h in ipairs(hls) do
    spans[i] = { h[1] - 1, h[2], h[3], h[4], h[4]:find('^UpHot') and 300 or h[4]:find('Card[BIWDE]') and 100 or 200 }
    sig[i] = h[1] .. ',' .. h[2] .. ',' .. h[3] .. h[4]
  end
  sig = buf .. ':' .. table.concat(sig, ';')
  if sig ~= M._sig then
    require('up.paint').set(buf, spans)
    M._sig = sig
  end
end

return M
