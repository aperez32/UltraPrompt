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
  vim.o.statusline = [[ ULTRAPROMPT ▸ %{get(b:, 'up_name', expand('%:t'))}%=Alt-n new · Alt-x close · Alt-j/k switch · Alt-s stats · Alt-a achievements · Alt-r restart · Alt-q quit ]]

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
  -- which hook events the installed Claude Code supports (probed in the background)
  pcall(vim.system, { 'claude', '--version' }, { text = true }, function(r)
    telemetry._version = r and r.stdout and r.stdout:match('(%d+%.%d+%.%d+)') or false
  end)

  if opts.claudecode ~= false then M.setup_claudecode() end
  -- coming back from Alt-r: resume the sessions it saved
  require('up.app').setup()
  vim.api.nvim_create_autocmd('VimEnter', { once = true, callback = function()
    vim.schedule(function()
      require('up.app').restore()
      vim.defer_fn(function() require('up.app').offer_continue() end, 2500)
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
  map({ 'n', 't' }, '<A-n>', function() sessions.open_sidebar(); sessions.new({}) end, { desc = 'new Claude session' })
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

  -- what Claude shows in its own status line
  telemetry.status_text = function(p)
    local rec = stats.sessions[p.session_id]
    local b = rec and rec.b or stats.bucket()
    local t = stats.today()
    return string.format('ULTRAPROMPT ▸ %d tools ✗%d · +%d −%d · today %d prompts $%.2f', b.tools, b.tool_fail, b.added, b.removed, t.prompts, t.cost)
  end

  local cmd = vim.api.nvim_create_user_command
  cmd('UpClaude', function(a) sessions.open_sidebar(); sessions.new({ cwd = a.args ~= '' and vim.fn.expand(a.args) or nil }) end, { nargs = '?', complete = 'dir' })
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
  cmd('UpRoll', function(a) require('up.wingman').roll({ line = a.args ~= '' and a.args or nil }) end, { nargs = '?' })
  cmd('UpFlash',function() require('up.flash').pulse({ duration = 1500 }); require('up.flash').strobe(nil, 6) end, {})
  cmd('UpSound', function(a) require('up.sound').play(a.args ~= '' and a.args or 'combo') end, { nargs = '?', complete = function() return vim.tbl_keys(require('up.sound').effects) end })
  cmd('UpDemo', function(a) require('up.demo').run({ which = a.args ~= '' and a.args or 1 }) end, { nargs = '?', complete = function() return { '1', '2' } end })
  cmd('UpResume', function(a) require('up.resume').command(a.args) end,
    { nargs = '?', desc = 'resume a Claude Code session here (picker, an id, or last)' })
  cmd('UpContinue', function() require('up.app').continue() end, { desc = 'reopen the Claude sessions you had up last time' })
  cmd('UpClose', function(a) sessions.close(nil, { force = a.bang }) end, { bang = true })
  cmd('UpQuit', function(a) require('up.app').quit({ force = a.bang }) end, { bang = true })
  cmd('UpRestart', function(a) require('up.app').restart({ force = a.bang }) end, { bang = true })
  cmd('UpAchievements', function() require('up.achievements').toggle_list() end, {})
  cmd('UpSlots', function(a) require('up.slots').pull({ outcome = a.args ~= '' and a.args or nil }) end,
    { nargs = '?', complete = function() return { 'jackpot', 'triple', 'pair', 'near', 'loss' } end })
  cmd('UpStats', function() require('up.dashboard').toggle() end, {})
  cmd('UpFake', function(a) sessions.open_sidebar(); require('up.demo').fake({ name = a.args ~= '' and a.args or 'fake' }) end, { nargs = '?' })
end

-- claudecode.nvim provides the IDE side (diffs, selection, @-mentions). We
-- run its server but manage the Claude terminals ourselves, so every session
-- connects to the same server.
function M.setup_claudecode()
  local ok, cc = pcall(require, 'claudecode')
  if not ok then return end
  cc.setup({ terminal = { provider = 'none' }, log_level = 'warn', auto_start = true })
  require('up.sessions').ide_env = function()
    local st = require('claudecode.server.init').get_status()
    if not st.running or not st.port then return nil end
    return { ENABLE_IDE_INTEGRATION = 'true', FORCE_CODE_TERMINAL = 'true', CLAUDE_CODE_SSE_PORT = tostring(st.port) }
  end
end

return M
