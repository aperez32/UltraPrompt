-- Sessions: each one is a real interactive agent CLI (Claude Code, ...: see
-- up.agents) in a terminal buffer, shown in the main window, with live cards
-- in the left sidebar.

local telemetry = require('up.telemetry')
local agents = require('up.agents')
local events = require('up.events')
local stats = require('up.stats')
local sidebar = require('up.sidebar')
local api = vim.api
local M = { list = {}, cur = 0, by_id = {} }

local function uuid()
  local b = {}
  for i = 1, 16 do b[i] = math.random(0, 255) end
  b[7] = b[7] % 16 + 64  -- version 4
  b[9] = b[9] % 64 + 128 -- variant
  local h = {}
  for i = 1, 16 do h[i] = string.format('%02x', b[i]) end
  local s = table.concat(h)
  return s:sub(1, 8) .. '-' .. s:sub(9, 12) .. '-' .. s:sub(13, 16) .. '-' .. s:sub(17, 20) .. '-' .. s:sub(21, 32)
end
M.uuid = uuid

-- ---- windows ----------------------------------------------------------------

function M.sidebar_open() return M.side_win and api.nvim_win_is_valid(M.side_win) end

function M.main_win()
  if M.main and api.nvim_win_is_valid(M.main) then return M.main end
  for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
    if w ~= M.side_win and api.nvim_win_get_config(w).relative == '' then M.main = w; return w end
  end
  M.main = api.nvim_get_current_win()
  return M.main
end

function M.open_sidebar()
  if M.sidebar_open() then return end
  local main = M.main_win()
  M.side_buf = M.side_buf and api.nvim_buf_is_valid(M.side_buf) and M.side_buf or api.nvim_create_buf(false, true)
  M.side_win = api.nvim_open_win(M.side_buf, false, { split = 'left', win = main, width = sidebar.width })
  for k, v in pairs({ number = false, relativenumber = false, signcolumn = 'no', winfixwidth = true, cursorline = false, wrap = false, list = false }) do
    vim.wo[M.side_win][k] = v
  end
  -- expand / collapse a session's subagents: Enter, Tab or za on its lines,
  -- or a click (which then hands the keyboard back to the session)
  local function toggle_here(back)
    local sid = sidebar.sid_at(api.nvim_win_get_cursor(0)[1])
    if sid then require('up.subagents').toggle(sid) end
    if back and M.list[M.cur] then
      api.nvim_set_current_win(M.main_win())
      vim.cmd.startinsert()
    end
  end
  for _, key in ipairs({ '<CR>', '<Tab>', 'za' }) do
    vim.keymap.set('n', key, function() toggle_here(false) end, { buffer = M.side_buf, nowait = true })
  end
  vim.keymap.set('n', '<LeftRelease>', function() toggle_here(true) end, { buffer = M.side_buf })
  M.render()
end

function M.render()
  if M.sidebar_open() then sidebar.render(M.list, M.cur, M.side_buf) end
end

-- Re-render ~8 fps while anything animates (busy spinners, waiting blink).
local ticker
local function animating()
  if require('up.combo').active() then return true end -- the combo meter drains
  local xp = require('up.xp')
  if xp.last_level and vim.uv.now() - xp.last_level < 3000 then return true end -- level-up flash
  if require('up.subagents').any_running() then return true end -- their spinners and timers
  for _, s in ipairs(M.list) do
    local rec = stats.sessions[s.id]
    if not s.exited and rec and (rec.state == 'busy' or rec.state == 'waiting') then return true end
    if require('up.movers').top(s.id) then return true end -- keep the hot number flashing
  end
  return false
end
local function tick()
  if ticker then return end
  ticker = require('up.anim').every(125, function()
    M.render()
    if not animating() then ticker = nil; return false end
  end)
end

events.on('*', function(e)
  if e.src == 'status' and e.kind == 'StatusLine' then return end
  -- while the ticker runs it draws the next frame anyway (busy agents send
  -- dozens of events a second; one render per frame is plenty)
  if ticker then return end
  M.render()
  if animating() then tick() end
end)

-- ---- sessions ---------------------------------------------------------------

-- opts: { agent (an up.agents name; default Claude Code), cwd, name,
-- args (extra CLI args), bin (another executable for the agent, in tests),
-- resume (an existing session id, it keeps its id), cmd (a plain program
-- instead of an agent, e.g. a fake one in tests and demos), env }
function M.new(opts)
  opts = opts or {}
  -- the card's id: the conversation's own, unless a card that started on it has
  -- moved to another one since (/resume) and still goes by that id
  local id = opts.resume
  if not id or M.by_id[id] then id = uuid() end
  local cwd = opts.cwd or vim.fn.getcwd()
  local agent = not opts.cmd and agents.get(opts.agent) or nil
  if not opts.cmd and not agent then
    vim.notify('ultraprompt: no agent called ' .. tostring(opts.agent), vim.log.levels.ERROR)
    return nil
  end
  -- what Alt-n's "don't ask again" opens: the agent you started last
  if agent and not opts.resume then agents.remember(agent.name) end
  local info = { id = opts.resume or id, cwd = cwd, resume = opts.resume ~= nil }
  local cmd = opts.cmd or agent.command(info, opts)
  local env = vim.tbl_extend('force', telemetry.env(), agent and agent.env and agent.env(info) or {}, { UP_SESSION = id }, opts.env or {})

  local buf = api.nvim_create_buf(true, false)
  local win = M.main_win()
  api.nvim_win_set_buf(win, buf)
  local s = { id = id, native = opts.resume or id, buf = buf, cwd = cwd, name = opts.name or vim.fn.fnamemodify(cwd, ':t'), resumed = opts.resume ~= nil,
    agent = agent and agent.name or nil, t0 = vim.uv.now() }
  api.nvim_win_call(win, function()
    s.job = vim.fn.jobstart(cmd, {
      term = true, cwd = cwd, env = env,
      on_exit = function(_, code)
        if s.closing then return end -- closed on purpose: its card is already gone
        s.exited = true
        events.emit({ src = 'up', kind = 'up.session_list', d = { exited = s.name } })
        s.exit_code = code
        local rec = stats.sessions[id]
        if rec then stats.set_state(rec, 'exited') end
        M.render()
      end,
    })
  end)
  vim.b[buf].up_session = id
  vim.b[buf].up_name = s.name
  -- a resumed session may still carry 'exited' from its last run here; it's
  -- alive again (some CLIs send nothing until the first prompt)
  local rec = stats.session(id)
  if opts.resume and rec.state == 'exited' then stats.set_state(rec, 'idle') end
  table.insert(M.list, s)
  M.by_id[id] = s
  M.cur = #M.list
  M.render()
  events.emit({ src = 'up', kind = 'up.session_list', d = { added = s.name } })
  return s
end

function M.current() return M.list[M.cur] end

-- The card (in any window) whose agent is on conversation `native` right now.
function M.on_conversation(native)
  for _, s in pairs(M.by_id) do
    if (s.native or s.id) == native then return s end
  end
end

-- opts.user: you pressed a key for it (counted by up.human)
function M.switch(i, opts)
  local s = M.list[i]
  if not s then return end
  local from = M.list[M.cur]
  local insert = api.nvim_get_mode().mode == 't'
  M.cur = i
  local win = M.main_win()
  api.nvim_win_set_buf(win, s.buf)
  if api.nvim_get_current_win() ~= win then api.nvim_set_current_win(win) end
  if insert then vim.cmd.startinsert() end
  -- looking at a finished session marks it seen
  local rec = stats.sessions[s.id]
  if rec and rec.state == 'done' then stats.set_state(rec, 'idle') end
  M.render()
  if opts and opts.user then require('up.human').switched(from and from.id, s.id) end
end

function M.next(opts) if #M.list > 0 then M.switch(M.cur % #M.list + 1, opts) end end
function M.prev(opts) if #M.list > 0 then M.switch((M.cur - 2) % #M.list + 1, opts) end end

-- Text currently visible in a session's terminal.
function M.screen(s)
  return table.concat(api.nvim_buf_get_lines(s.buf, 0, -1, false), '\n')
end

-- Type into a session as if from the keyboard (goes through Neovim's key
-- encoding, so <S-CR> etc. reach the program the way real keys do).
function M.send_keys(s, keys)
  M.switch(M.index(s))
  api.nvim_input((api.nvim_get_mode().mode == 't' and '' or 'i') .. keys)
end

function M.index(s)
  for i, x in ipairs(M.list) do if x == s then return i end end
end

-- Close a session: end its process and remove its card. opts.force skips the
-- "it's still working" question. -> true when closed.
function M.close(s, opts)
  opts = opts or {}
  s = s or M.current()
  if not s then return false end
  local rec = stats.sessions[s.id]
  local working = not s.exited and rec and (rec.state == 'busy' or rec.state == 'waiting')
  if working and not opts.force and not require('up.app').confirmed('close', { s.name }) then return false end
  local i = M.index(s)
  s.closing = true
  pcall(vim.fn.jobstop, s.job)
  table.remove(M.list, i)
  M.by_id[s.id] = nil
  stats.sessions[s.id] = nil
  -- show a neighbor (or an empty buffer) where it was, then drop its buffer
  local win = M.main_win()
  if #M.list > 0 then
    M.cur = math.min(i, #M.list)
    if api.nvim_win_get_buf(win) == s.buf then api.nvim_win_set_buf(win, M.list[M.cur].buf) end
  else
    M.cur = 0
    if api.nvim_win_get_buf(win) == s.buf then api.nvim_win_set_buf(win, api.nvim_create_buf(true, true)) end
  end
  if api.nvim_buf_is_valid(s.buf) then pcall(api.nvim_buf_delete, s.buf, { force = true }) end
  if #M.list > 0 and api.nvim_get_current_win() == win and api.nvim_get_mode().mode ~= 't' then
    vim.cmd.startinsert()
  end
  M.render()
  events.emit({ src = 'up', kind = 'up.session_list', d = { closed = s.name, age = vim.uv.now() - s.t0 } })
  local a = agents.of(s)
  require('up.banner').toast('closed ' .. s.name .. (a and a.store and ' · :UpResume brings it back' or ''), { kind = 'info', ms = 2500 })
  return true
end

function M.close_all()
  for _, s in ipairs(M.list) do pcall(vim.fn.jobstop, s.job) end
end

return M
