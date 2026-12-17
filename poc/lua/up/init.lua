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
  vim.o.statusline = [[ ULTRAPROMPT ▸ %{get(b:, 'up_name', expand('%:t'))}%=Alt-j/k switch · Alt-s stats · Ctrl-\ Ctrl-n normal mode ]]

  local sessions = require('up.sessions')
  local telemetry = require('up.telemetry')
  local events = require('up.events')
  local stats = require('up.stats')
  require('up.reaper').setup()
  telemetry.start()
  stats.setup()
  require('up.alerts').setup()
  require('up.movers').setup()
  -- which hook events the installed Claude Code supports (probed in the background)
  pcall(vim.system, { 'claude', '--version' }, { text = true }, function(r)
    telemetry._version = r and r.stdout and r.stdout:match('(%d+%.%d+%.%d+)') or false
  end)

  if opts.claudecode ~= false then M.setup_claudecode() end

  -- keys: Neovim's terminal model. In terminal mode every key goes to Claude
  -- except <C-\>; <C-\><C-n> is normal mode. Alt keys work from anywhere.
  local map = vim.keymap.set
  map({ 'n', 't' }, '<A-j>', sessions.next, { desc = 'next session' })
  map({ 'n', 't' }, '<A-k>', sessions.prev, { desc = 'prev session' })
  for i = 1, 9 do map({ 'n', 't' }, '<A-' .. i .. '>', function() sessions.switch(i) end, { desc = 'session ' .. i }) end
  map({ 'n', 't' }, '<A-s>', function() require('up.dashboard').toggle() end, { desc = 'telemetry dashboard' })
  map('n', 'gt', sessions.next)
  map('n', 'gT', sessions.prev)
  map('n', '<CR>', 'i')

  -- live effects from telemetry (the game layer will take these over)
  events.on('UserPromptSubmit', function()
    require('up.sound').play('blip')
    require('up.flash').pulse({ duration = 400 })
    require('up.slots').maybe()
  end)
  events.on('up.tool', function(e)
    local d = e.d.diff
    if d and d.added + d.removed >= 20 then
      require('up.banner').show(string.format('+%d -%d', d.added, d.removed), { ms = 900, sub = e.d.name })
    end
  end)

  -- a metric suddenly running far above its normal pace
  events.on('up.surge', function(e)
    require('up.banner').toast(string.format('▲ SURGE: %s %s in %ds · %.0f× normal', e.d.label, e.d.text, require('up.movers').WINDOW, e.d.heat), { kind = 'warn' })
    require('up.flash').pulse({ duration = 700 })
    require('up.sound').play('combo')
  end)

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
  cmd('UpRoll', function(a) require('up.wingman').roll({ line = a.args ~= '' and a.args or nil }) end, { nargs = '?' })
  cmd('UpFlash',function() require('up.flash').pulse({ duration = 1500 }); require('up.flash').strobe(nil, 6) end, {})
  cmd('UpSound', function(a) require('up.sound').play(a.args ~= '' and a.args or 'combo') end, { nargs = '?', complete = function() return vim.tbl_keys(require('up.sound').effects) end })
  cmd('UpDemo', function() require('up.demo').run() end, {})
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
