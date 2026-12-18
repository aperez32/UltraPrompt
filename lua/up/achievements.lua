-- Achievements (TACTICS.md #10): unlocked once, kept forever, four rarities.
-- Each pays XP and gets a console-style "ACHIEVEMENT UNLOCKED" box sliding up
-- from the bottom; legendary ones also get a banner. Secret ones show as ???
-- until earned. :UpAchievements / Alt-a lists them all.
--
-- What unlocks them:
--   rule   a game rule fired (game.lua), optionally `count` times in total
--   stat   an all-time counter (stats.lua) reached `at`
--   level  your XP level reached `level`
--   slot   a slot machine outcome (`slot`), optionally `count` times
--
-- Emits up.achievement { id, name, desc, rarity, xp }.

local events = require('up.events')
local api = vim.api
local uv = vim.uv
local M = {}

M.RARITY = {
  common = { xp = 25, color = '#c9d1d9', label = 'COMMON' },
  rare = { xp = 75, color = '#4fa3ff', label = 'RARE' },
  epic = { xp = 200, color = '#b26bff', label = 'EPIC' },
  legendary = { xp = 500, color = '#ff9b1a', label = 'LEGENDARY' },
}

M.LIST = {
  -- you
  { id = 'hello', name = 'Hello, World', desc = 'Send your first prompt', rarity = 'common', stat = 'prompts', at = 1 },
  { id = 'goblin', name = 'Prompt Goblin', desc = 'Send 100 prompts', rarity = 'rare', stat = 'prompts', at = 100 },
  { id = 'dragon', name = 'Prompt Dragon', desc = 'Send 1,000 prompts', rarity = 'epic', stat = 'prompts', at = 1000 },
  { id = 'minimum', name = 'Minimum Effort', desc = 'Prompt with three words or fewer', rarity = 'common', rule = 'lazy_prompt' },
  { id = 'calm', name = 'Inside Voice', desc = 'Prompt in all caps', rarity = 'common', rule = 'rage_prompt' },
  { id = 'polite', name = 'Please and Thank You', desc = 'Be polite to a machine', rarity = 'common', rule = 'polite' },
  { id = 'novel', name = 'Wrote a Novel', desc = 'Send a prompt over 1,500 characters', rarity = 'rare', rule = 'essay' },
  { id = 'night', name = 'Night Shift', desc = 'Prompt between midnight and 5am', rarity = 'rare', rule = 'night_owl' },
  { id = 'ctrlc', name = 'Ctrl-C Enjoyer', desc = 'Interrupt an agent mid-turn', rarity = 'common', rule = 'interrupted' },
  { id = 'escfeel', name = 'The Esc Key Has Feelings', desc = 'Mash Esc', rarity = 'common', rule = 'esc_spam' },
  { id = 'warrior', name = 'Keyboard Warrior', desc = 'Type a prompt at 120 WPM', rarity = 'epic', rule = 'keyboard_warrior' },
  -- switching around
  { id = 'surfer', name = 'Channel Surfer', desc = 'Switch sessions 5 times in one burst', rarity = 'common', rule = 'channel_surfing' },
  { id = 'indecisive', name = 'Indecisive', desc = 'Switch sessions 20 times in one burst', rarity = 'epic', rule = 'cant_decide', secret = true },
  { id = 'cutinline', name = 'Cut in Line', desc = 'Force a queued prompt through with Ctrl-Enter', rarity = 'common', rule = 'send_now' },
  { id = 'nopatience', name = 'No Patience', desc = 'Force queued prompts through 25 times', rarity = 'rare', rule = 'send_now', count = 25 },
  { id = 'vertigo', name = 'Vertigo', desc = 'Switch sessions 120 times in one burst', rarity = 'legendary', rule = 'vertigo', secret = true },
  { id = 'tabletennis', name = 'Table Tennis', desc = 'Bounce between two sessions six times', rarity = 'rare', rule = 'ping_pong' },
  { id = 'tour', name = 'Grand Tour', desc = 'Check on every agent (3+) in a few seconds', rarity = 'rare', rule = 'grand_tour' },
  { id = 'pot', name = 'Watched Pot', desc = 'Keep checking on an agent that is still working', rarity = 'common', rule = 'watched_pot' },
  { id = 'commitment', name = 'Commitment Issues', desc = 'Close a session seconds after opening it', rarity = 'common', rule = 'commitment_issues' },
  -- combos
  { id = 'warm', name = 'Warming Up', desc = 'Reach a 3x combo', rarity = 'common', rule = 'combo_3' },
  { id = 'fire', name = 'On Fire', desc = 'Reach a 5x combo', rarity = 'rare', rule = 'combo_5' },
  { id = 'rampage', name = 'Rampage', desc = 'Reach an 8x combo', rarity = 'epic', rule = 'combo_8' },
  { id = 'godlike', name = 'Godlike', desc = 'Reach a 13x combo', rarity = 'epic', rule = 'combo_13' },
  { id = 'beyond', name = 'Beyond Godlike', desc = 'Reach a 21x combo', rarity = 'legendary', rule = 'combo_21', secret = true },
  { id = 'highscore', name = 'High Scorer', desc = 'Set a new combo high score', rarity = 'rare', rule = 'high_score' },
  -- the agents' work
  { id = 'toolbox', name = 'Toolbox', desc = '1,000 tool calls', rarity = 'rare', stat = 'tools', at = 1000 },
  { id = 'overlord', name = 'Automation Overlord', desc = '10,000 tool calls', rarity = 'legendary', stat = 'tools', at = 10000 },
  { id = 'kilo', name = 'Kiloliner', desc = 'Change 1,000 lines', rarity = 'rare', stat = 'added', at = 1000 },
  { id = 'bigedit', name = 'Big Brain Edit', desc = 'A 200-line edit', rarity = 'rare', rule = 'huge_edit' },
  { id = 'monster', name = 'Nobody Will Review This', desc = 'A 1,000-line edit', rarity = 'epic', rule = 'monster_diff' },
  { id = 'wrecking', name = 'Wrecking Ball', desc = 'An edit that deletes 100 more lines than it adds', rarity = 'rare', rule = 'demolition' },
  { id = 'tilted', name = 'Tilted', desc = 'Three failures in a row', rarity = 'common', rule = 'tilt' },
  { id = 'protilt', name = 'Professional Tilter', desc = 'Tilt five times', rarity = 'rare', rule = 'tilt', count = 5 },
  { id = 'green', name = 'Green Thumb', desc = 'Turn failing tests green', rarity = 'common', rule = 'red_to_green' },
  { id = 'firsttry', name = 'First Try, No Notes', desc = 'Tests pass on the first run after edits', rarity = 'rare', rule = 'first_try' },
  { id = 'scratch', name = 'Not a Scratch', desc = 'A flawless turn', rarity = 'rare', rule = 'flawless' },
  { id = 'danger', name = 'Living Dangerously', desc = 'Run rm -rf, sudo or a force push', rarity = 'rare', rule = 'danger_command' },
  { id = 'coffee', name = 'Hold My Coffee', desc = 'Get asked to approve something scary', rarity = 'rare', rule = 'scary_ask' },
  { id = 'research', name = 'Down the Rabbit Hole', desc = 'Six reads in a row', rarity = 'common', rule = 'research_mode' },
  { id = 'hive', name = 'Hive Mind', desc = 'Three subagents at once', rarity = 'epic', rule = 'swarm' },
  { id = 'goldfish', name = 'Goldfish Memory', desc = 'Compact the context', rarity = 'rare', rule = 'memory_wipe' },
  { id = 'edge', name = 'Living on the Edge', desc = 'Fill 90% of the context', rarity = 'rare', rule = 'ctx_90' },
  -- shipping
  { id = 'local', name = 'Shipped (Locally)', desc = 'Commit', rarity = 'common', rule = 'commit' },
  { id = 'shipped', name = 'Actually Shipped', desc = 'Push', rarity = 'rare', rule = 'push' },
  { id = 'pr', name = 'Pull Request Pioneer', desc = 'Open a pull request', rarity = 'epic', rule = 'pr_opened' },
  -- sessions
  { id = 'doubletap', name = 'Double Tap', desc = 'Two agents finish within 5s', rarity = 'rare', rule = 'double_kill' },
  { id = 'hattrick', name = 'Hat Trick', desc = 'Three agents finish within 5s', rarity = 'epic', rule = 'triple_kill' },
  { id = 'inbox', name = 'Inbox Zero', desc = 'Every agent done at once', rarity = 'common', rule = 'all_clear' },
  { id = 'fullhouse', name = 'Full House', desc = 'Three agents running', rarity = 'rare', rule = 'full_house_3' },
  { id = 'octopus', name = 'Octopus', desc = 'Eight agents running', rarity = 'legendary', rule = 'full_house_8', secret = true },
  { id = 'speedrun', name = 'Speedrunner', desc = 'A turn with edits in under 15s', rarity = 'common', rule = 'speedrun' },
  { id = 'marathon', name = 'Marathoner', desc = 'A turn over 10 minutes', rarity = 'rare', rule = 'marathon' },
  -- money and tokens
  { id = 'spender', name = 'Big Spender', desc = 'Spend $10 in a day', rarity = 'rare', rule = 'spend_10' },
  { id = 'whale', name = 'Whale', desc = 'Spend $100 in a day', rarity = 'legendary', rule = 'spend_100', secret = true },
  { id = 'tenmil', name = 'Ten Million', desc = '10M tokens in a day', rarity = 'epic', rule = 'tokens_10000000' },
  -- slots
  { id = 'seven', name = '777', desc = 'Hit the slot jackpot', rarity = 'epic', slot = 'jackpot' },
  { id = 'soclose', name = 'So Close, Every Time', desc = 'Ten slot near misses', rarity = 'rare', slot = 'near', count = 10 },
  { id = 'bailout', name = 'Too Big to Fail', desc = 'Get bailed out by the house', rarity = 'common', slot = 'bailout' },
  -- the psychic
  { id = 'prophet', name = 'Self-Fulfilling Prophecy', desc = 'Send the prompt the psychic foretold', rarity = 'rare', rule = 'prophecy_fulfilled' },
  { id = 'still', name = 'Stargazer', desc = 'Keep checking on a working agent until the universe tells you to stop', rarity = 'rare', rule = 'spiral_watch' },
  { id = 'fooled', name = 'Into the Void', desc = 'Shout at your agents, and hear the universe answer', rarity = 'epic', rule = 'spiral_shout', secret = true },
  -- the Elder Spiral
  { id = 'sage', name = 'Cosmic Wisdom', desc = 'The Elder Spiral spoke to you', rarity = 'rare', rule = 'sage' },
  -- levels
  { id = 'lv5', name = 'Middle Management', desc = 'Reach level 5', rarity = 'rare', level = 5 },
  { id = 'lv10', name = 'Vibe Lord', desc = 'Reach level 10', rarity = 'epic', level = 10 },
  { id = 'lv20', name = 'Weekend Legend', desc = 'Reach level 20', rarity = 'legendary', level = 20 },
}
M.BY_ID = {}
for _, a in ipairs(M.LIST) do M.BY_ID[a.id] = a end

-- ---- state ----------------------------------------------------------------------------

local function fresh() return { unlocked = {}, counts = {} } end
local function path() return events.dir() .. '/achievements.json' end
function M.state()
  if not M._s then
    M._s = fresh()
    local f = io.open(path(), 'r')
    if f then
      local ok, d = pcall(vim.json.decode, f:read('*a'))
      f:close()
      if ok and type(d) == 'table' then M._s = vim.tbl_extend('force', fresh(), d) end
    end
  end
  return M._s
end
local function save()
  if M._nosave or require('up.stats').persist == false then return end
  local f = io.open(path(), 'w')
  if f then f:write(vim.json.encode(M.state())); f:close() end
end

-- A throwaway set (demos): nothing unlocked, never saved.
function M.sandbox(on)
  if on then
    M._real = M._real or M.state()
    M._s = fresh()
    M._nosave = true
  else
    if M._real then M._s, M._real = M._real, nil end
    M._nosave = false
  end
end

function M.unlocked(id) return M.state().unlocked[id] ~= nil end
function M.count() return vim.tbl_count(M.state().unlocked), #M.LIST end

function M.unlock(a)
  local s = M.state()
  if s.unlocked[a.id] then return false end
  s.unlocked[a.id] = os.time()
  save()
  local xp = a.xp or M.RARITY[a.rarity].xp
  events.emit({ src = 'up', kind = 'up.achievement', d = { id = a.id, name = a.name, desc = a.desc, rarity = a.rarity, xp = xp } })
  require('up.xp').award(xp, 'achievement')
  return true
end

-- ---- checks ----------------------------------------------------------------------------

local function bump(key)
  local s = M.state()
  s.counts[key] = (s.counts[key] or 0) + 1
  return s.counts[key]
end

-- a game rule fired
function M.rule(name)
  local n = bump('rule:' .. name)
  for _, a in ipairs(M.LIST) do
    if a.rule == name and n >= (a.count or 1) then M.unlock(a) end
  end
  save()
end

function M.slot(outcome)
  local n = bump('slot:' .. outcome)
  for _, a in ipairs(M.LIST) do
    if a.slot == outcome and n >= (a.count or 1) then M.unlock(a) end
  end
end

function M.check_stats()
  local all = require('up.stats').store.alltime
  for _, a in ipairs(M.LIST) do
    if a.stat and (all[a.stat] or 0) >= a.at then M.unlock(a) end
  end
end

function M.check_level(level)
  for _, a in ipairs(M.LIST) do
    if a.level and level >= a.level then M.unlock(a) end
  end
end

-- ---- the unlock box: slides up from the bottom, one at a time ---------------------------------

local function define_hl()
  for k, r in pairs(M.RARITY) do
    api.nvim_set_hl(0, 'UpAch_' .. k, { fg = r.color, bg = '#0b0d12', bold = true })
    api.nvim_set_hl(0, 'UpAchBorder_' .. k, { fg = r.color, bg = '#0b0d12', bold = true })
  end
  api.nvim_set_hl(0, 'UpAchBg', { fg = '#e8eef5', bg = '#0b0d12' })
  api.nvim_set_hl(0, 'UpAchDim', { fg = '#7d8796', bg = '#0b0d12' })
  api.nvim_set_hl(0, 'UpAchHead', { fg = '#ffd000', bg = '#0b0d12', bold = true })
end
define_hl()
api.nvim_create_autocmd('ColorScheme', { callback = define_hl })

local boxes, showing = {}, false
local ns = api.nvim_create_namespace('up.achievements')

local function show_next()
  if showing or #boxes == 0 then return end
  showing = true
  local d = table.remove(boxes, 1)
  local r = M.RARITY[d.rarity] or M.RARITY.common
  local head = '★ ACHIEVEMENT UNLOCKED ★'
  local lines = { head, d.name, d.desc, string.format('%s · +%d XP', r.label, d.xp) }
  local w = 0
  for _, l in ipairs(lines) do w = math.max(w, vim.fn.strdisplaywidth(l)) end
  w = w + 6
  for i, l in ipairs(lines) do
    local pad = w - vim.fn.strdisplaywidth(l)
    lines[i] = string.rep(' ', math.floor(pad / 2)) .. l .. string.rep(' ', pad - math.floor(pad / 2))
  end
  local A = require('up.banner').area()
  local col = A.col + math.floor((A.w - w - 2) / 2)
  local target = vim.o.lines - #lines - 5
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  api.nvim_buf_set_extmark(buf, ns, 0, 0, { end_col = #lines[1], hl_group = 'UpAchHead' })
  api.nvim_buf_set_extmark(buf, ns, 1, 0, { end_col = #lines[2], hl_group = 'UpAch_' .. d.rarity })
  api.nvim_buf_set_extmark(buf, ns, 2, 0, { end_col = #lines[3], hl_group = 'UpAchDim' })
  api.nvim_buf_set_extmark(buf, ns, 3, 0, { end_col = #lines[4], hl_group = 'UpAch_' .. d.rarity })
  local win = api.nvim_open_win(buf, false, {
    relative = 'editor', row = vim.o.lines - 2, col = col, width = w, height = 1,
    style = 'minimal', border = 'rounded', zindex = 255, focusable = false, noautocmd = true,
  })
  vim.wo[win].winhighlight = 'NormalFloat:UpAchBg,FloatBorder:UpAchBorder_' .. d.rarity
  require('up.sound').play('achieve')
  local t0, hold = uv.now(), d.rarity == 'legendary' and 4500 or 3200
  local rain = require('up.banner').RAINBOW
  require('up.anim').every(40, function(frame)
    if not api.nvim_win_is_valid(win) then showing = false; vim.schedule(show_next); return false end
    local e = uv.now() - t0
    local h, row
    if e < 300 then
      -- slide up, growing to full height
      local p = e / 300
      h = math.max(1, math.floor(#lines * p + 0.5))
      row = math.floor(vim.o.lines - 2 - (vim.o.lines - 2 - target) * p)
    elseif e < hold then
      h, row = #lines, target
    elseif e < hold + 250 then
      local p = (e - hold) / 250
      h, row = #lines, math.floor(target + (vim.o.lines - target) * p)
    else
      require('up.anim').close_win(win)
      pcall(api.nvim_buf_delete, buf, { force = true })
      showing = false
      vim.schedule(show_next)
      return false
    end
    api.nvim_win_set_config(win, { relative = 'editor', row = math.min(row, vim.o.lines - 2 - h), col = col, height = h })
    if d.rarity == 'legendary' or d.rarity == 'epic' then
      vim.wo[win].winhighlight = 'NormalFloat:UpAchBg,FloatBorder:' .. (d.rarity == 'legendary' and ('UpBannerBorder' .. (frame % #rain + 1)) or 'UpAchBorder_epic')
    end
  end)
end

-- ---- :UpAchievements --------------------------------------------------------------------------

local list_win
function M.toggle_list()
  if list_win and api.nvim_win_is_valid(list_win) then
    require('up.anim').close_win(list_win)
    list_win = nil
    return
  end
  local s = M.state()
  local got, total = M.count()
  local lines, marks = { string.format(' ACHIEVEMENTS  %d/%d', got, total), '' }, { { 0, 'UpAchHead' } }
  for _, rarity in ipairs({ 'legendary', 'epic', 'rare', 'common' }) do
    lines[#lines + 1] = ' ' .. M.RARITY[rarity].label
    marks[#marks + 1] = { #lines - 1, 'UpAch_' .. rarity }
    for _, a in ipairs(M.LIST) do
      if a.rarity == rarity then
        local when = s.unlocked[a.id]
        if when then
          lines[#lines + 1] = string.format('  ★ %-26s %s', a.name, a.desc)
          marks[#marks + 1] = { #lines - 1, 'UpAch_' .. rarity }
        elseif a.secret then
          lines[#lines + 1] = '  ☆ ???                        secret'
          marks[#marks + 1] = { #lines - 1, 'UpAchDim' }
        else
          lines[#lines + 1] = string.format('  ☆ %-26s %s', a.name, a.desc)
          marks[#marks + 1] = { #lines - 1, 'UpAchDim' }
        end
      end
    end
    lines[#lines + 1] = ''
  end
  local w = 0
  for _, l in ipairs(lines) do w = math.max(w, vim.fn.strdisplaywidth(l)) end
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  for _, m in ipairs(marks) do api.nvim_buf_set_extmark(buf, ns, m[1], 0, { end_col = #lines[m[1] + 1], hl_group = m[2] }) end
  local h = math.min(#lines, vim.o.lines - 4)
  list_win = api.nvim_open_win(buf, false, {
    relative = 'editor', row = math.floor((vim.o.lines - h) / 2) - 1, col = math.floor((vim.o.columns - w - 2) / 2),
    width = w + 1, height = h, style = 'minimal', border = 'rounded', zindex = 160, focusable = true, noautocmd = true,
  })
  vim.wo[list_win].winhighlight = 'NormalFloat:UpAchBg,FloatBorder:UpAchHead'
  return list_win
end

-- ---- setup -------------------------------------------------------------------------------------

function M.setup()
  if M._setup then return end
  M._setup = true
  events.on('up.achievement', function(e)
    table.insert(boxes, e.d)
    vim.schedule(show_next)
    if e.d.rarity == 'legendary' then
      vim.schedule(function()
        require('up.banner').show('LEGENDARY', { sub = e.d.name, sound = 'jackpot', tier = 4, style = 'assemble', ms = 2600 })
        require('up.juice').coins({ n = 80 })
      end)
    end
  end)
  -- all-time counters, after stats has seen the event
  for _, k in ipairs({ 'UserPromptSubmit', 'up.tool' }) do
    events.on(k, function() vim.schedule(M.check_stats) end)
  end
  events.on('up.level', function(e) M.check_level(e.d.level) end)
  events.on('up.slot', function(e) M.slot(e.d.outcome) end)
end

return M
