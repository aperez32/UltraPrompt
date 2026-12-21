-- Windows: one ULTRAPROMPT holds several, one project each, like browser
-- tabs. A window is a Neovim tab page with its own folder (tab-local cwd),
-- agent sessions, sidebar and main pane. Alt-h / Alt-l flip between them,
-- Alt-w picks one (or opens a new one for a project folder), Alt-Shift-x
-- closes the current one, and the bottom left of the screen shows how the
-- other windows are doing.
--
-- up.sessions keeps its interface (list, cur, side_win, side_buf, main) for
-- the window you are looking at; leaving a tab page saves those into its
-- window and entering one loads them back. Session ids stay app-wide
-- (sessions.by_id), so a background window's agents keep reporting. Effects
-- (banners, characters, coins...) are app-wide too: they come along when you
-- flip, mid-animation (anim.follow).
--
-- Events: up.window { kind = 'switch'|'new'|'close', name }.

local util = require('up.util')
local api = vim.api
local events = require('up.events')
local M = { list = {}, cur = 0 }

local FIELDS = { 'list', 'cur', 'side_win', 'side_buf', 'main' }

local function sessions() return require('up.sessions') end

local function save(w)
  if not w then return end
  local s = sessions()
  for _, f in ipairs(FIELDS) do w.state[f] = s[f] end
end

local function load(w)
  local s = sessions()
  for _, f in ipairs(FIELDS) do s[f] = w.state[f] end
  s.list = s.list or {}
  s.cur = s.cur or 0
end

function M.current() return M.list[M.cur] end

function M.index_of_tab(tab)
  for i, w in ipairs(M.list) do if w.tab == tab then return i end end
end

local function project_name(cwd) return vim.fn.fnamemodify(cwd, ':t') end

-- The window that holds this session (any window), and its index.
function M.of_session(sid)
  for i, w in ipairs(M.list) do
    local list = i == M.cur and sessions().list or w.state.list
    for _, s in ipairs(list or {}) do
      if s.id == sid then return w, i end
    end
  end
end

-- Every session in every window: { { s, w } }.
function M.all_sessions()
  local out = {}
  for i, w in ipairs(M.list) do
    local list = i == M.cur and sessions().list or w.state.list
    for _, s in ipairs(list or {}) do out[#out + 1] = { s = s, w = w } end
  end
  return out
end

-- Counts for a window: { busy, waiting, done, total }.
function M.counts(w)
  local stats = require('up.stats')
  local list = w == M.current() and sessions().list or w.state.list
  local c = { busy = 0, waiting = 0, done = 0, total = 0 }
  for _, s in ipairs(list or {}) do
    if not s.exited then
      c.total = c.total + 1
      local rec = stats.sessions[s.id]
      local st = rec and rec.state
      if st == 'busy' then c.busy = c.busy + 1
      elseif st == 'waiting' then c.waiting = c.waiting + 1
      elseif st == 'done' then c.done = c.done + 1 end
    end
  end
  return c
end

-- ---- switching ---------------------------------------------------------------------

function M.switch(i)
  local w = M.list[i]
  if not w or i == M.cur then return end
  if api.nvim_tabpage_is_valid(w.tab) then api.nvim_set_current_tabpage(w.tab) end -- TabLeave/TabEnter swap the state
  local main = sessions().main_win()
  if sessions().list[sessions().cur] and main and api.nvim_win_is_valid(main) then
    api.nvim_set_current_win(main)
    vim.cmd.startinsert()
  end
end

function M.next() if #M.list > 1 then M.switch(M.cur % #M.list + 1) end end
function M.prev() if #M.list > 1 then M.switch((M.cur - 2) % #M.list + 1) end end

-- A new window for a project folder (and switch to it). -> the window
function M.new(cwd, name)
  cwd = vim.fn.fnamemodify(vim.fn.expand(cwd or vim.fn.getcwd()), ':p'):gsub('/$', '')
  if vim.fn.isdirectory(cwd) == 0 then
    vim.notify('ultraprompt: no such folder: ' .. cwd, vim.log.levels.ERROR)
    return nil
  end
  vim.cmd('tabnew') -- TabLeave saves the window we were in
  local w = { tab = api.nvim_get_current_tabpage(), cwd = cwd, name = name or project_name(cwd),
    state = { list = {}, cur = 0, main = api.nvim_get_current_win() } }
  table.insert(M.list, w)
  M.cur = #M.list
  load(w)
  vim.cmd('tcd ' .. vim.fn.fnameescape(cwd)) -- new sessions here start in the project
  vim.bo.bufhidden = 'wipe'
  sessions().open_sidebar()
  events.emit({ src = 'up', kind = 'up.window', d = { kind = 'new', name = w.name } })
  return w
end

-- Close the current window: its sessions end (they can be resumed), the
-- tab page goes. The last window stays.
function M.close()
  if #M.list < 2 then return false end
  local w = M.current()
  for _, s in ipairs(vim.list_extend({}, sessions().list)) do sessions().close(s, { force = true }) end
  local tab = w.tab
  table.remove(M.list, M.cur)
  M.cur = 0 -- nothing to save on the way out
  local nxt = M.list[1]
  api.nvim_set_current_tabpage(nxt.tab)
  if api.nvim_tabpage_is_valid(tab) then
    pcall(vim.cmd, 'tabclose ' .. api.nvim_tabpage_get_number(tab))
  end
  events.emit({ src = 'up', kind = 'up.window', d = { kind = 'close', name = w.name } })
  return true
end

-- Alt-Shift-x and :UpWindowClose: like close(), but asks again while this
-- window's agents work or wait on you, and says why the last window stays.
function M.close_asking()
  if #M.list < 2 then
    require('up.banner').toast('the last window stays · Alt-q quits', { kind = 'info', ms = 2500 })
    return false
  end
  local app = require('up.app')
  if not app.confirmed('close the window', app.busy(sessions().list)) then return false end
  return M.close()
end

-- Alt-w: every window, plus a new one.
function M.pick()
  local items = {}
  for i, w in ipairs(M.list) do
    local c = M.counts(w)
    local bits = {}
    if c.busy > 0 then bits[#bits + 1] = c.busy .. ' working' end
    if c.waiting > 0 then bits[#bits + 1] = c.waiting .. ' NEED YOU' end
    if c.done > 0 then bits[#bits + 1] = c.done .. ' done' end
    items[#items + 1] = { i = i, label = string.format('%s%s', w.name, #bits > 0 and ('  · ' .. table.concat(bits, ' · ')) or '') }
  end
  items[#items + 1] = { new = true, label = '+ New window: a project folder…' }
  vim.ui.select(items, { prompt = 'Windows', format_item = function(it) return it.label end }, function(choice)
    if not choice then return end
    if choice.new then
      vim.ui.input({ prompt = 'Project folder: ', default = vim.fn.fnamemodify(vim.fn.getcwd(), ':h') .. '/', completion = 'dir' }, function(dir)
        if dir and vim.trim(dir) ~= '' then
          local w = M.new(dir)
          if w then require('up').new_session() end
        end
      end)
    else
      M.switch(choice.i)
    end
  end)
end

-- ---- the strip at the bottom left -------------------------------------------------------

local SPIN = { '⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏' }

-- `[1 ultraprompt] 2 blog ✓ · 3 weekend ⠹2 ‼1` with statusline highlights
function M.strip()
  if #M.list < 2 then return '' end
  local frame = math.floor(vim.uv.now() / 125)
  local parts = {}
  for i, w in ipairs(M.list) do
    if i == M.cur then
      parts[#parts + 1] = '%#UpWinCur# ' .. i .. ' ' .. w.name .. ' %*'
    else
      local c = M.counts(w)
      local s = '%#UpWinOther#' .. i .. ' ' .. w.name
      if c.waiting > 0 then s = s .. ' %#UpWinWait#‼' .. c.waiting end
      if c.busy > 0 then s = s .. ' %#UpWinBusy#' .. SPIN[frame % #SPIN + 1] .. c.busy end
      if c.done > 0 then s = s .. ' %#UpWinDone#✓' .. (c.done > 1 and c.done or '') end
      parts[#parts + 1] = s .. '%*'
    end
  end
  return ' ' .. table.concat(parts, '%#UpWinOther# · %*') .. '  '
end

local function colors(set)
  set('UpWinCur', { fg = '#000000', bg = '#ffb000', bold = true })
  set('UpWinOther', { fg = '#a9b6c8', bg = '#1d2430' })
  set('UpWinBusy', { fg = '#22d3d0', bg = '#1d2430', bold = true })
  set('UpWinWait', { fg = '#ff3b5c', bg = '#1d2430', bold = true })
  set('UpWinDone', { fg = '#3dff8f', bg = '#1d2430', bold = true })
end

-- ---- setup ------------------------------------------------------------------------

function M.setup()
  if M._setup then return end
  M._setup = true
  util.highlights(colors)
  vim.o.showtabline = 0 -- the strip at the bottom left is our tab line
  local cwd = vim.fn.getcwd()
  M.list = { { tab = api.nvim_get_current_tabpage(), cwd = cwd, name = project_name(cwd), state = {} } }
  M.cur = 1
  save(M.list[1])
  api.nvim_create_autocmd('TabLeave', { callback = function() save(M.current()) end })
  api.nvim_create_autocmd('TabEnter', { callback = function()
    require('up.anim').follow()
    local i = M.index_of_tab(api.nvim_get_current_tabpage())
    if not i then return end
    M.cur = i
    load(M.list[i])
    sessions().render()
    events.emit({ src = 'up', kind = 'up.window', d = { kind = 'switch', name = M.list[i].name } })
  end })
  -- keep the strip current while anything moves (throttled)
  local pending = false
  events.on('*', function()
    if pending then return end
    pending = true
    vim.defer_fn(function() pending = false; vim.cmd.redrawstatus() end, 250)
  end)
end

return M
