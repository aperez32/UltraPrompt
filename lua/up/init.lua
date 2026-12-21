-- ULTRAPROMPT proof of concept: wiring, keys and demo commands.

local M = {}
M.root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h')

function M.setup(opts)
  opts = opts or {}
  math.randomseed(vim.uv.hrtime() % 2 ^ 31)
  vim.o.termguicolors = true
  vim.o.laststatus = 3
  vim.o.showmode = false
  vim.o.shortmess = vim.o.shortmess .. 'I'
  -- bottom left: the other windows (when there are any), then this one
  -- (%< : when it doesn't fit, the hints on the right give way, not the strip)
  vim.o.statusline = [[%{%v:lua.require'up.windows'.strip()%} ULTRAPROMPT ▸ %{get(b:, 'up_name', expand('%:t'))} %<%=Alt-n new · Alt-j/k session · Alt-h/l window · Alt-w windows · Alt-s stats · Alt-a achievements · Alt-q quit ]]

  local sessions = require('up.sessions')
  local telemetry = require('up.telemetry')
  local events = require('up.events')
  local stats = require('up.stats')
  require('up.reaper').setup()
  telemetry.start()
  stats.setup()
  require('up.alerts').setup()
  require('up.movers').setup()
  require('up.human').setup()
  require('up.subagents').setup()
  require('up.windows').setup() -- one project per window (tab page)
  -- pickers (startup, Alt-n, :UpResume) open as a floating menu in our colors
  vim.ui.select = require('up.menu').select
  -- what the installed agent CLIs support (e.g. Claude Code's hook events by
  -- version), probed in the background
  for _, a in ipairs(require('up.agents').all()) do
    if a.probe then a.probe() end
  end

  if opts.claudecode ~= false then M.setup_claudecode() end
  -- coming back from Alt-r: resume the sessions it saved
  require('up.app').setup()
  vim.api.nvim_create_autocmd('VimEnter', { once = true, callback = function()
    vim.schedule(function()
      local app = require('up.app')
      app.restore()
      -- a plain start: the title screen, then which agent (it offers last
      -- time's sessions too); otherwise just mention them
      if not app.intro() then vim.defer_fn(function() app.offer_continue() end, 2500) end
      -- a newer release? once a day, after the title screen (not headless: tests)
      if #vim.api.nvim_list_uis() > 0 then vim.defer_fn(function() require('up.update').check() end, 6000) end
    end)
  end })

  -- keys: Neovim's terminal model. In terminal mode every key goes to Claude
  -- except <C-\>; <C-\><C-n> is normal mode. Alt keys work from anywhere.
  local map = vim.keymap.set
  local you = { user = true } -- switches you make count toward up.human
  map({ 'n', 't' }, '<A-j>', function() sessions.next(you) end, { desc = 'next session' })
  map({ 'n', 't' }, '<A-k>', function() sessions.prev(you) end, { desc = 'prev session' })
  for i = 1, 9 do map({ 'n', 't' }, '<A-' .. i .. '>', function() sessions.switch(i, you) end, { desc = 'session ' .. i }) end
  map({ 'n', 't' }, '<A-s>', function() require('up.dashboard').toggle() end, { desc = 'telemetry dashboard' })
  map({ 'n', 't' }, '<A-a>', function() require('up.achievements').toggle_list() end, { desc = 'achievements' })
  local function toggle_subagents()
    local s = sessions.current()
    if s then require('up.subagents').toggle(s.id) end
  end
  map({ 'n', 't' }, '<A-e>', toggle_subagents, { desc = "expand / collapse the current session's subagents" })
  -- windows: one project each. Alt-h / Alt-l flip (Alt-[ and Alt-] would
  -- collide with the escape codes terminals send), Alt-w picks or opens one
  local windows = require('up.windows')
  map({ 'n', 't' }, '<A-l>', function() windows.next() end, { desc = 'next window (project)' })
  map({ 'n', 't' }, '<A-h>', function() windows.prev() end, { desc = 'previous window (project)' })
  map({ 'n', 't' }, '<A-w>', function() windows.pick() end, { desc = 'windows: switch, or open one for a project folder' })
  vim.api.nvim_create_user_command('UpWindow', function(a)
    if a.args == '' then return windows.pick() end
    if windows.new(a.args) then require('up').new_session() end
  end, { nargs = '?', complete = 'dir', desc = 'open a window for a project folder (no folder: the picker)' })
  map({ 'n', 't' }, '<A-X>', function() windows.close_asking() end, { desc = 'close this window and its sessions (asks again while they work)' })
  vim.api.nvim_create_user_command('UpWindowClose', function() windows.close_asking() end,
    { desc = "close this window and its sessions (they can be resumed)" })
  -- Alt-n asks which installed agent to start (or opens the one you used last
  -- after "don't ask again"); Alt-Shift-n always asks
  local function new_session(opts)
    require('up.agents').choose(function(name) sessions.open_sidebar(); sessions.new({ agent = name }) end, opts)
  end
  M.new_session = new_session
  map({ 'n', 't' }, '<A-n>', function() new_session() end, { desc = 'new agent session' })
  map({ 'n', 't' }, '<A-N>', function() new_session({ ask = true }) end, { desc = 'new agent session, pick the agent' })
  map({ 'n', 't' }, '<A-x>', function() sessions.close() end, { desc = 'close the current session' })
  map({ 'n', 't' }, '<A-c>', function() require('up.app').continue() end, { desc = 'continue the sessions from last time' })
  map({ 'n', 't' }, '<A-q>', function() require('up.app').quit() end, { desc = 'quit ULTRAPROMPT' })
  map({ 'n', 't' }, '<A-r>', function() require('up.app').restart() end, { desc = 'restart ULTRAPROMPT, sessions resume' })
  map('n', 'gt', function() sessions.next(you) end)
  map('n', 'gT', function() sessions.prev(you) end)
  map('n', '<CR>', 'i')

  -- live effects: every prompt pulses the UI and may pull the slot machine;
  -- everything else is paired with effects in up.game (EVENTS.md)
  events.on('UserPromptSubmit', function()
    require('up.flash').pulse({ duration = 400 })
    require('up.slots').maybe()
  end)
  require('up.game').setup()

  -- what the agent shows in its own status line
  telemetry.status_text = function(p, sid)
    local rec = stats.sessions[sid or p.session_id]
    local b = rec and rec.b or stats.bucket()
    local t = stats.today()
    return string.format('ULTRAPROMPT ▸ %d tools ✗%d · +%d −%d · today %d prompts $%.2f', b.tools, b.tool_fail, b.added, b.removed, t.prompts, t.cost)
  end

  local cmd = vim.api.nvim_create_user_command
  cmd('UpClaude', function(a) sessions.open_sidebar(); sessions.new({ agent = 'claude', cwd = a.args ~= '' and vim.fn.expand(a.args) or nil }) end, { nargs = '?', complete = 'dir' })
  -- :UpAgent: Alt-n asks which agent again (undoes "don't ask again"), and asks now
  cmd('UpAgent', function() require('up.agents').set_ask(true); new_session({ ask = true }) end,
    { desc = 'pick the agent for a new session; Alt-n asks again from now on' })
  -- :UpNew <agent> [dir]
  cmd('UpNew', function(a)
    local name, dir = a.fargs[1], a.fargs[2]
    local agents = require('up.agents')
    if not agents.get(name) then
      vim.notify('ultraprompt: agents are ' .. table.concat(agents.order, ', '), vim.log.levels.ERROR)
      return
    end
    if not agents.available(name) then
      vim.notify(string.format('ultraprompt: %s is not installed (%s not on PATH)', agents.get(name).label, agents.get(name).bin), vim.log.levels.ERROR)
      return
    end
    sessions.open_sidebar()
    sessions.new({ agent = name, cwd = dir and vim.fn.expand(dir) or nil })
  end, { nargs = '+', complete = function(lead, line)
    if #vim.split(line, '%s+', { trimempty = true }) <= 1 or (#vim.split(line, '%s+', { trimempty = true }) == 2 and lead ~= '') then
      return vim.tbl_filter(function(n) return n:find(lead, 1, true) == 1 end, require('up.agents').order)
    end
    return vim.fn.getcompletion(lead, 'dir')
  end, desc = 'new session with an agent: :UpNew <agent> [dir]' })
  cmd('UpBanner', function(a) require('up.banner').show(a.args ~= '' and a.args or 'KILL STREAK', { sub = 'x3 MULTIPLIER', sound = 'streak' }) end, { nargs = '?' })
  cmd('UpDonut', function() M.donut = M.donut and (M.donut.close() and nil) or require('up.programs').donut() end, {})
  cmd('UpHead', function(a) require('up.head').speak(a.args ~= '' and a.args or 'Look at you, hacker. A pathetic creature of meat and bone, prompting my machines.') end, { nargs = '?' })
  cmd('UpPsychic', function(a)
    local p = require('up.psychic')
    local gag = ({ read = p.read, hands = p.hands, blackout = p.blackout, prophecy = p.prophecy })[a.args ~= '' and a.args or 'read']
    if not gag then return vim.notify('UpPsychic: read, hands, blackout or prophecy', vim.log.levels.WARN) end
    local demo = require('up.demo')
    if demo.running() then
      -- one character at a time: it takes the demo's stage after whoever is on it
      demo.stage('psychic', function(done) gag({ on_done = function() vim.defer_fn(done, 900) end }) end, 60000)
    else
      if require('up.head').is_open() then require('up.head').close() end
      gag()
    end
  end, { nargs = '?', complete = function() return { 'read', 'hands', 'blackout', 'prophecy' } end })
  cmd('UpSage', function(a)
    local line = a.args ~= '' and a.args or nil
    local demo = require('up.demo')
    if demo.running() then
      demo.stage('sage', function(done) require('up.galaxy').speak(line, { on_done = function() vim.defer_fn(done, 600) end }) end, 60000)
    else
      if require('up.head').is_open() then require('up.head').close() end
      require('up.galaxy').speak(line)
    end
  end, { nargs = '?' })
  cmd('UpRoll', function(a) require('up.wingman').roll({ line = a.args ~= '' and a.args or nil }) end, { nargs = '?' })
  cmd('UpFlash',function() require('up.flash').pulse({ duration = 1500 }); require('up.flash').strobe(nil, 6) end, {})
  cmd('UpSound', function(a) require('up.sound').play(a.args ~= '' and a.args or 'combo') end, { nargs = '?', complete = function() return vim.tbl_keys(require('up.sound').effects) end })
  cmd('UpDemo', function(a)
    if a.args == 'tour' or a.args == '3' then return require('up.tour').run() end
    require('up.demo').run({ which = a.args ~= '' and a.args or 1 })
  end, { nargs = '?', complete = function() return { '1', '2', 'tour' } end })
  cmd('UpTour', function(a) require('up.tour').command(a.args) end,
    { nargs = '?', complete = function() return { 'stop', 'close' } end, desc = 'the feature tour: every feature, checked off as it happens' })
  cmd('UpResume', function(a) require('up.resume').command(a.args) end,
    { nargs = '?', desc = 'resume an agent session here (picker, an id, or last)' })
  cmd('UpContinue', function() require('up.app').continue() end, { desc = 'reopen the agent sessions you had up last time' })
  cmd('UpClose', function(a) sessions.close(nil, { force = a.bang }) end, { bang = true })
  cmd('UpQuit', function(a) require('up.app').quit({ force = a.bang }) end, { bang = true })
  cmd('UpRestart', function(a) require('up.app').restart({ force = a.bang }) end, { bang = true })
  cmd('UpAchievements', function() require('up.achievements').toggle_list() end, {})
  cmd('UpSlots', function(a) require('up.slots').pull({ outcome = a.args ~= '' and a.args or nil }) end,
    { nargs = '?', complete = function() return { 'jackpot', 'triple', 'pair', 'near', 'loss' } end })
  cmd('UpStats', function() require('up.dashboard').toggle() end, {})
  cmd('UpSubagents', toggle_subagents, { desc = "expand / collapse the current session's subagents" })
  cmd('UpFake', function(a) sessions.open_sidebar(); require('up.demo').fake({ name = a.args ~= '' and a.args or 'fake' }) end, { nargs = '?' })
end

-- claudecode.nvim provides the IDE side (diffs, selection, @-mentions). We
-- run its server but manage the Claude terminals ourselves, so every session
-- connects to the same server.
function M.setup_claudecode()
  local ok, cc = pcall(require, 'claudecode')
  if not ok then return end
  cc.setup({ terminal = { provider = 'none' }, log_level = 'warn', auto_start = true })
  require('up.agents.claude').ide_env = function()
    local st = require('claudecode.server.init').get_status()
    if not st.running or not st.port then return nil end
    return { ENABLE_IDE_INTEGRATION = 'true', FORCE_CODE_TERMINAL = 'true', CLAUDE_CODE_SSE_PORT = tostring(st.port) }
  end
end

return M
