-- Quitting and restarting ULTRAPROMPT, and closing a session.
--
--   Alt-x  close the current session: end its process and remove its card
--          (asks first if it's mid-turn or waiting on you). The agent's
--          saved session stays, so :UpResume can bring it back.
--   Alt-q  quit. If an agent is mid-turn or waiting on you, it asks first
--          (Alt-q again within 3s).
--   Alt-r  restart in place: the open agent sessions are saved, ULTRAPROMPT
--          exits with RESTART_CODE, the bin/ultraprompt launcher starts it
--          again, and the new instance resumes each session (e.g. claude
--          --resume keeps the conversation). For picking up code changes.

local api = vim.api
local uv = vim.uv
local M = {}

M.RESTART_CODE = 75
M.CONFIRM_MS = 3000

function M.restart_file() return vim.fn.stdpath('state') .. '/restart.json' end

-- sessions still working: { names }
function M.busy()
  local stats, out = require('up.stats'), {}
  -- every window's sessions (quitting ends them all)
  local all = vim.tbl_map(function(x) return x.s end, require('up.windows').all_sessions())
  if #all == 0 then all = require('up.sessions').list end
  for _, s in ipairs(all) do
    local rec = stats.sessions[s.id]
    if not s.exited and rec and (rec.state == 'busy' or rec.state == 'waiting') then out[#out + 1] = s.name end
  end
  return out
end

local armed = {}
local KEYS = { quit = 'Alt-q', restart = 'Alt-r', close = 'Alt-x' }
-- true when it is fine to go ahead (nothing busy, or asked twice).
-- busy: names of the agents in the way (default: every busy session)
function M.confirmed(what, busy)
  busy = busy or M.busy()
  if #busy == 0 then return true end
  local now = uv.now()
  if armed[what] and now - armed[what] < M.CONFIRM_MS then armed[what] = nil; return true end
  armed[what] = now
  require('up.banner').toast(string.format('%s still working · %s again to %s', table.concat(busy, ', '),
    KEYS[what] or what, what), { kind = 'warn', ms = M.CONFIRM_MS })
  return false
end
local confirmed = M.confirmed

local function exit(code)
  pcall(require('up.events').flush)
  pcall(require('up.stats').save)
  if code and code ~= 0 then vim.cmd('cquit ' .. code) else vim.cmd('qall!') end
end

function M.quit(opts)
  opts = opts or {}
  if not opts.force and not confirmed('quit') then return false end
  exit(0)
  return true
end

-- The agent sessions to bring back after a restart: those whose agent keeps
-- sessions we can resume (fake agents and other programs are left out).
function M.snapshot()
  local sessions, agents, windows = require('up.sessions'), require('up.agents'), require('up.windows')
  local out = {}
  local wins = #windows.list > 0 and windows.list or { { state = {} } }
  for wi, w in ipairs(wins) do
    local front = #windows.list == 0 or wi == windows.cur
    local list = front and sessions.list or w.state.list or {}
    local cur = front and sessions.cur or w.state.cur
    for i, s in ipairs(list) do
      local a = agents.of(s)
      if a and a.store and not s.exited and require('up.resume').find(s.native or s.id, a.name) then
        -- window: which one it was in (win 1 = the one ULTRAPROMPT starts in)
        out[#out + 1] = { id = s.native or s.id, agent = a.name, cwd = s.cwd, name = s.name, current = i == cur,
          win = wi, window = w.name, window_cwd = w.cwd, front = front }
      end
    end
  end
  return out
end

-- Everything to bring back: the sessions, and the windows in their own right
-- (one whose agents can't be resumed, or with none yet, comes back too).
function M.saved_state()
  local windows = require('up.windows')
  return { at = os.time(), sessions = M.snapshot(), win = windows.cur,
    windows = vim.tbl_map(function(w) return { name = w.name, cwd = w.cwd } end, windows.list) }
end

function M.restart(opts)
  opts = opts or {}
  if not opts.force and not confirmed('restart') then return false end
  local f = io.open(M.restart_file(), 'w')
  if f then f:write(vim.json.encode(M.saved_state())); f:close() end
  if opts.dry then return true end
  exit(M.RESTART_CODE)
  return true
end

-- Open the saved windows that aren't open. -> { saved index = index here }
-- saved: what saved_state() wrote (older files: only the sessions know theirs)
local function open_windows(list, saved)
  local windows = require('up.windows')
  local want = saved and saved.windows or {}
  if #want == 0 then
    for _, x in ipairs(list) do
      if x.win and x.window_cwd then want[x.win] = { name = x.window, cwd = x.window_cwd } end
    end
  end
  -- saved window -> the one here: the first is the one we start in; the others
  -- by folder (each used once, so two windows on one folder stay two) or new
  local at, used = { [1] = 1 }, { [1] = true }
  for k = 2, table.maxn(want) do
    local w = want[k]
    for i, here in ipairs(w and windows.list or {}) do
      if not at[k] and not used[i] and here.cwd == w.cwd then at[k] = i end
    end
    if w and not at[k] and windows.new(w.cwd, w.name) then at[k] = windows.cur end
    if at[k] then used[at[k]] = true end
  end
  return at
end

-- Resume a list of saved sessions ({ id, agent, cwd, name, current }), one
-- after another. The previous instance's agent processes may still be
-- shutting down, so each gets up to ~6s to let go of its session. Lists saved
-- before there was more than one agent have no `agent`: Claude Code.
-- what: 'restarted' | 'continued' (for the toast)
-- saved: what saved_state() wrote, for the windows.
function M.resume_all(list, what, saved)
  local resume, sessions = require('up.resume'), require('up.sessions')
  local n, cur, cur_win, already, empty = 0, nil, nil, 0, 0
  M.restored = nil
  M.restoring_workspace = true -- don't record a half-restored set
  local at = open_windows(list, saved)
  cur_win = saved and at[saved.win] or nil
  local function open(i, tries)
    local x = list[i]
    if not x then
      M.restoring_workspace = false
      M.save_workspace({ keep_if_empty = true })
      -- back to the window and session you were looking at
      require('up.windows').switch(cur_win or 1)
      if cur and sessions.index(cur) then sessions.switch(sessions.index(cur)) end
      local banner = require('up.banner')
      if n > 0 then banner.toast(string.format('%s · %d session%s back', what, n, n == 1 and '' or 's'), { kind = 'info' })
      elseif already > 0 and already + empty == #list then banner.toast('everything from last time is already open', { kind = 'info' })
      end
      if empty > 0 then banner.toast(string.format('%d session%s never got a prompt: nothing to bring back', empty, empty == 1 and '' or 's'), { kind = 'info' }) end
      M.restored = n
      return
    end
    if sessions.on_conversation(x.id) then already = already + 1; return open(i + 1, 0) end -- already open here
    local agent = x.agent or require('up.agents').DEFAULT
    if not resume.find(x.id, agent) then empty = empty + 1; return open(i + 1, 0) end -- never got a prompt: nothing to resume
    -- into its window (none: its folder is gone)
    local target = at[x.win or 1]
    if not target then return open(i + 1, 0) end
    require('up.windows').switch(target)
    if resume.in_use(x.id, agent) and tries < 12 then
      return vim.defer_fn(function() open(i, tries + 1) end, 500)
    end
    local s = resume.open({ id = x.id, agent = agent, cwd = x.cwd, title = x.name })
    if s then
      n = n + 1
      if x.current then
        local _, wi = require('up.windows').of_session(s.id)
        if x.front or not cur then cur = s; cur_win = cur_win or wi end
      end
    end
    open(i + 1, 0)
  end
  open(1, 0)
  return #list
end

-- On startup: resume the sessions a restart left (if it was just now).
function M.restore()
  local path = M.restart_file()
  local f = io.open(path, 'r')
  if not f then return 0 end
  local ok, d = pcall(vim.json.decode, f:read('*a'))
  f:close()
  os.remove(path)
  if not ok or type(d) ~= 'table' or os.time() - (d.at or 0) > 120 then return 0 end
  M.restarting = true
  return M.resume_all(d.sessions or {}, 'restarted', d)
end

-- ---- the workspace: the set of agent sessions you had up --------------------------------------

function M.workspace_file() return vim.fn.stdpath('state') .. '/workspace.json' end

-- Remember the open agent sessions. Called whenever the set changes and on
-- quit; quitting with none open keeps the last set (opts.keep_if_empty).
function M.save_workspace(opts)
  opts = opts or {}
  if M.restoring_workspace then return end -- don't record a half-restored set
  local state = M.saved_state()
  if #state.sessions == 0 and opts.keep_if_empty then return end
  local f = io.open(M.workspace_file(), 'w')
  if f then f:write(vim.json.encode(state)); f:close() end
end

function M.workspace()
  local f = io.open(M.workspace_file(), 'r')
  if not f then return nil end
  local ok, d = pcall(vim.json.decode, f:read('*a'))
  f:close()
  return ok and type(d) == 'table' and d or nil
end

-- :UpContinue / Alt-c / bin/ultraprompt --continue
function M.continue()
  local ws = M.workspace()
  local list = ws and ws.sessions or {}
  if #list == 0 then
    -- nothing saved (yet: it's kept from now on): pick a session instead
    require('up.banner').toast('nothing saved from last time yet · pick a session to resume', { kind = 'info', ms = 5000 })
    require('up.resume').command('')
    return 0
  end
  require('up.sessions').open_sidebar()
  return M.resume_all(list, 'continued', ws)
end

-- On a plain start: mention the set waiting from last time.
function M.offer_continue()
  if M.restarting or #require('up.sessions').list > 0 then return end
  local ws = M.workspace()
  local n = ws and ws.sessions and #ws.sessions or 0
  if n == 0 then return end
  local ago = os.time() - (ws.at or 0)
  local when = ago < 3600 and (math.floor(ago / 60) .. 'm ago') or ago < 86400 and (math.floor(ago / 3600) .. 'h ago') or (math.floor(ago / 86400) .. 'd ago')
  require('up.banner').toast(string.format('%d session%s from last time (%s) · Alt-c to continue', n, n == 1 and '' or 's', when), { kind = 'info', ms = 8000 })
end

-- ---- the startup screen -----------------------------------------------------------------

-- A plain start: the ULTRAPROMPT title (the demo's), then which agent to
-- start, with last time's sessions and the demo as choices too. Not after a
-- restart or with --resume/--continue (sessions are coming back), not in the
-- demos, not without a screen (tests). -> true when it showed.
-- Under the title: one of these, a different one each launch.
M.TAGLINES = {
  'PULL THE LEVER. SEE WHERE IT GETS YOU.',
  'THE HOUSE ALWAYS SHIPS.',
  "ONE MORE PROMPT. THEN YOU'LL STOP.",
  'INSERT PROMPT TO CONTINUE.',
  'PLACE YOUR BETS. THE TOKENS ARE ON YOU.',
  "FEELING LUCKY? THE TESTS AREN'T.",
  'NO REFUNDS. NO REVIEWS. NO REGRETS.',
  'DOUBLE OR NOTHING ON THAT REFACTOR.',
  'READ THE DIFF? IN THIS ECONOMY?',
  'THE JACKPOT IS ONE PROMPT AWAY.',
  'NOBODY HAS EVER LOST AT PROMPTING.',
  'THE STREAK IS ALMOST YOURS. KEEP GOING.',
  'SHIP NOW. UNDERSTAND LATER.',
  'THE MACHINES ARE HUNGRY. FEED THEM.',
  'WHAT COULD POSSIBLY GO WRONG?',
  'YOUR AGENTS ARE WARMED UP. ARE YOU?',
  'ALL IN ON A FRIDAY NIGHT DEPLOY.',
  'THE CLOCK STOPPED. YOU DID NOT.',
  'EVERY PROMPT A WINNING TICKET. ALMOST.',
  'YOU CAN QUIT ANY TIME YOU WANT.',
}

-- A random tagline, never last launch's.
function M.tagline()
  local path = vim.fn.stdpath('state') .. '/tagline'
  local f = io.open(path, 'r')
  local prev = f and f:read('*l') or nil
  if f then f:close() end
  local pick
  repeat pick = M.TAGLINES[math.random(#M.TAGLINES)] until pick ~= prev or #M.TAGLINES < 2
  f = io.open(path, 'w')
  if f then f:write(pick, '\n'); f:close() end
  return pick
end

function M.intro()
  if M.restarting or #require('up.sessions').list > 0 or vim.env.UP_DEMO == '1'
    or vim.env.UP_NO_INTRO == '1' or #vim.api.nvim_list_uis() == 0 then return false end
  local anim, flash = require('up.anim'), require('up.flash')
  flash.pulse({ duration = 2000 })
  -- the title stays up (upper middle) until you choose; the menu opens under it
  M.title = require('up.banner').show('ULTRAPROMPT', { sub = M.tagline(),
    sound = 'streak', ms = 10 * 60000, now = true, style = 'assemble', anchor = 'upper' })
  anim.after(500, function() flash.strobe(nil, 4) end)
  anim.after(1200, M.pick_start)
  return true
end

local function close_title(delay)
  local t = M.title
  M.title = nil
  if t then require('up.anim').after(delay or 0, function() t.close() end) end
end

-- What to start with: an agent, last time's sessions, or the demo.
function M.pick_start()
  if #require('up.sessions').list > 0 then return close_title() end -- something started meanwhile
  local extra = {}
  local ws = M.workspace()
  local n = ws and ws.sessions and #ws.sessions or 0
  if n > 0 then
    local ago = os.time() - (ws.at or 0)
    local when = ago < 3600 and (math.floor(ago / 60) .. 'm ago') or ago < 86400 and (math.floor(ago / 3600) .. 'h ago') or (math.floor(ago / 86400) .. 'd ago')
    extra[#extra + 1] = { top = true, run = M.continue,
      label = string.format('↻ Continue last time (%d session%s, %s)', n, n == 1 and '' or 's', when) }
  end
  extra[#extra + 1] = { label = '▶ Watch the demo (fake agents, free)', run = function() require('up.demo').run({ which = 1 }) end }
  local rect = M.title and M.title.rect
  -- with sessions to continue, ask even after "don't ask again"
  require('up').new_session({
    extra = extra, ask = n > 0, prompt = 'Start with which agent?', row = rect and (rect.row + rect.h + 1) or nil,
    on_pick = function() close_title(300) end, on_cancel = function() close_title() end,
  })
  -- "don't ask again" opened the agent straight away
  if #require('up.sessions').list > 0 then close_title(800) end
end

function M.setup()
  if M._setup then return end
  M._setup = true
  local events = require('up.events')
  -- keep the workspace current as sessions come and go
  events.on('up.session_list', function() M.save_workspace() end)
  vim.api.nvim_create_autocmd('VimLeavePre', { callback = function() M.save_workspace({ keep_if_empty = true }) end })
end

return M
