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

  local sessions = require('up.sessions')
  local telemetry = require('up.telemetry')
  telemetry.start()

  if opts.claudecode ~= false then M.setup_claudecode() end

  -- keys: Neovim's terminal model. In terminal mode every key goes to Claude
  -- except <C-\>; <C-\><C-n> is normal mode. Alt-j/k switch from anywhere.
  local map = vim.keymap.set
  map({ 'n', 't' }, '<A-j>', sessions.next, { desc = 'next session' })
  map({ 'n', 't' }, '<A-k>', sessions.prev, { desc = 'prev session' })
  map('n', 'gt', sessions.next)
  map('n', 'gT', sessions.prev)
  map('n', '<CR>', 'i')

  -- live effects from telemetry
  telemetry.on('UserPromptSubmit', function()
    require('up.sound').play('blip')
    require('up.flash').pulse({ duration = 400 })
  end)
  telemetry.on('PostToolUse', function(msg)
    local d = telemetry.diff_size(msg)
    if d and d.added + d.removed > 0 then
      require('up.sound').play('coin')
      require('up.banner').show(string.format('+%d -%d', d.added, d.removed), { ms = 900, sub = msg.tool_name })
    end
  end)
  telemetry.on('Stop', function() require('up.sound').play('combo') end)
  telemetry.on('Notification', function() require('up.sound').play('alarm') end)
  telemetry.on('StatusLine', function(msg)
    local cost = msg.cost and msg.cost.total_cost_usd or 0
    return string.format('ULTRAPROMPT ▸ $%.4f ▸ %d prompts', cost, #vim.tbl_filter(function(e) return e.event == 'UserPromptSubmit' end, telemetry.log))
  end)

  local cmd = vim.api.nvim_create_user_command
  cmd('UpClaude', function(a) sessions.open_sidebar(); sessions.new({ cwd = a.args ~= '' and vim.fn.expand(a.args) or nil }) end, { nargs = '?', complete = 'dir' })
  cmd('UpBanner', function(a) require('up.banner').show(a.args ~= '' and a.args or 'KILL STREAK', { sub = 'x3 MULTIPLIER', sound = 'streak' }) end, { nargs = '?' })
  cmd('UpDonut', function() M.donut = M.donut and (M.donut.close() and nil) or require('up.programs').donut() end, {})
  cmd('UpHead', function(a) require('up.head').speak(a.args ~= '' and a.args or 'Look at you, hacker. A pathetic creature of meat and bone, prompting my machines.') end, { nargs = '?' })
  cmd('UpRoll', function(a) require('up.wingman').roll({ line = a.args ~= '' and a.args or nil }) end, { nargs = '?' })
  cmd('UpFlash',function() require('up.flash').pulse({ duration = 1500 }); require('up.flash').strobe(nil, 6) end, {})
  cmd('UpSound', function(a) require('up.sound').play(a.args ~= '' and a.args or 'combo') end, { nargs = '?', complete = function() return vim.tbl_keys(require('up.sound').effects) end })
  cmd('UpDemo', function() M.demo() end, {})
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

-- Everything at once.
function M.demo()
  local anim = require('up.anim')
  require('up.flash').pulse({ duration = 2500 })
  require('up.banner').show('KILL STREAK', { sub = '5 PROMPTS · x3 MULTIPLIER', sound = 'streak', ms = 2200 })
  anim.after(600, function() require('up.flash').strobe(nil, 5) end)
  anim.after(2400, function() require('up.wingman').roll() end)
  anim.after(4600, function()
    M.donut = M.donut or require('up.programs').donut({ row = 2, col = 2 })
    require('up.head').speak('Look at you, hacker. Five prompts and you think you are a god.')
  end)
end

return M
