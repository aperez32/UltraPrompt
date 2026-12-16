-- Proof-of-concept checks against the real interactive `claude` (haiku, a few
-- tiny prompts). Run: poc/tests/run claude
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h') .. '/lib.lua')
local api = vim.api
local uv = vim.uv
local sessions = require('up.sessions')
local tel = require('up.telemetry')
vim.o.columns, vim.o.lines = 160, 50

-- Sandbox folder for test files (trust approved by the user for this folder).
local root = require('up').root
local sandbox = root .. '/.sandbox'
vim.fn.mkdir(sandbox, 'p')
local debug_log = sandbox .. '/alpha-debug.log'
for _, p in ipairs({ debug_log, sandbox .. '/poc.txt', sandbox .. '/ide.txt' }) do os.remove(p) end

local function events(s, name)
  local out = {}
  for _, e in ipairs(tel.log) do
    if e.msg.session_id == s.id and e.event == name then out[#out + 1] = e end
  end
  return out
end

local function screen(s) return sessions.screen(s) end

-- Start a claude session and get it to its input prompt (accepting the
-- folder-trust dialog if it shows up).
local function start(name, args)
  local s = sessions.new({ name = name, cwd = sandbox, args = args })
  local ok, err = pcall(T.wait, 45000, function()
    -- The user approved trusting the sandbox folder (and only that folder).
    local scr = screen(s)
    if scr:find('trust this folder') and scr:find('poc/%.sandbox') then
      if scr:find('❯ Yes, I trust') then sessions.send_keys(s, '<CR>')
      elseif scr:find('❯ No, exit') then sessions.send_keys(s, '<Down>') end
      return false
    end
    return #events(s, 'SessionStart') > 0 and screen(s):find('ULTRAPROMPT ▸')
  end, name .. ' to start')
  if not ok then
    T.out('---- screen ----\n' .. screen(s):gsub('\n+$', '') .. '\n---- events: ' .. table.concat(s.events, ' ') .. ' · log ' .. #tel.log .. ' · job ' .. tostring(s.job) .. ' exit ' .. tostring(s.exit_code))
    error(err, 0)
  end
  T.sleep(500)
  return s
end

-- Type a prompt, then press Enter separately: Claude treats a burst of text
-- that ends in Enter as a paste and doesn't submit it.
local function prompt(s, text)
  sessions.send_keys(s, text)
  T.sleep(1000)
  sessions.send_keys(s, '<CR>')
end

local function dump(s)
  T.out('---- ' .. s.name .. ' screen ----\n' .. screen(s):gsub('\n+$', ''):sub(-2500) .. '\n---- events: ' .. table.concat(s.events, ' '))
end

local function turn(s, n, ms)
  local ok, err = pcall(T.wait, ms or 90000, function() return #events(s, 'Stop') >= n end, 'turn ' .. n .. ' to finish')
  if not ok then dump(s); error(err, 0) end
end

T.run(function()
  local A

  T.test('claude: real interactive Claude Code runs in a terminal buffer', function()
    sessions.open_sidebar()
    local t0 = uv.hrtime()
    A = start('alpha', { '--model', 'haiku', '--permission-mode', 'acceptEdits', '--debug-file', debug_log })
    T.note('ready in %.1fs (SessionStart hook received)', (uv.hrtime() - t0) / 1e9)
  end)
  if not A then return end

  T.test('claude: Shift-Enter makes a newline, Enter submits (hook fires)', function()
    sessions.send_keys(A, 'Reply with only the word pong.<S-CR>Nothing else.')
    T.sleep(800)
    local scr = screen(A)
    assert(scr:find('Reply with only the word pong%.') and scr:find('Nothing else%.'), 'input missing')
    T.eq(#events(A, 'UserPromptSubmit'), 0, 'Shift-Enter must not submit')
    local t0 = uv.hrtime()
    sessions.send_keys(A, '<CR>')
    T.wait(15000, function() return #events(A, 'UserPromptSubmit') == 1 end, 'UserPromptSubmit')
    T.note('Enter -> UserPromptSubmit hook in %.0fms', (uv.hrtime() - t0) / 1e6)
    local prompt = events(A, 'UserPromptSubmit')[1].msg.prompt
    assert(prompt:find('pong%.\nNothing else%.'), 'newline not in prompt: ' .. vim.inspect(prompt))
    turn(A, 1)
    T.note('Stop hook %.1fs after submit', (events(A, 'Stop')[1].t - t0) / 1e9)
    T.wait(5000, function() return screen(A):lower():find('pong') end, 'reply on screen')
  end)

  T.test('claude: our --settings hooks run alongside your own hooks', function()
    local log = io.open(debug_log):read('*a')
    local ours = log:find('nc %-U', 1, false)
    local yours = log:find('agent%-toolkit')
    for l in log:gmatch('[^\n]*SessionStart[^\n]*') do T.note('%s', l:sub(1, 160)) end
    assert(ours and yours, 'debug log shows ours=' .. tostring(ours ~= nil) .. ' yours=' .. tostring(yours ~= nil))
  end)

  T.test('claude: status line requests reach us and our reply is shown inside Claude', function()
    T.wait(10000, function() return screen(A):find('ULTRAPROMPT ▸') end, 'our status line in Claude')
    local st = events(A, 'StatusLine')
    assert(#st > 0, 'no status line payloads')
    local m = st[#st].msg
    T.note('status payload keys: %s', table.concat(vim.tbl_keys(m), ', '))
    T.note('cost so far: $%s', tostring(m.cost and m.cost.total_cost_usd))
    for l in screen(A):gmatch('[^\n]*ULTRAPROMPT[^\n]*') do T.note('claude shows: %s', vim.trim(l)) end
  end)

  T.test('claude: PostToolUse gives exact diff sizes', function()
    prompt(A, 'Create a file named poc.txt containing exactly three lines: a, b, c. Do nothing else.')
    turn(A, 2, 60000)
    local writes = vim.tbl_filter(function(e) return e.msg.tool_name == 'Write' end, events(A, 'PostToolUse'))
    if #writes == 0 then
      for _, e in ipairs(events(A, 'PostToolUse')) do
        T.note('PostToolUse %s input=%s response=%s', e.msg.tool_name, vim.inspect(e.msg.tool_input):sub(1, 200), vim.inspect(e.msg.tool_response):sub(1, 300))
      end
      error('no Write PostToolUse')
    end
    local d = tel.diff_size(writes[1].msg)
    T.note('Write diff: %s; tool_response keys: %s', vim.inspect(d), table.concat(vim.tbl_keys(writes[1].msg.tool_response or {}), ', '))
    assert(d and d.added == 3, 'expected +3')
    local pre = events(A, 'PreToolUse')
    T.note('events so far: %s', table.concat(A.events, ' '))
    assert(#pre > 0, 'no PreToolUse')
  end)

  T.test('claudecode.nvim: several Claude sessions connect to one IDE server', function()
    local st = require('claudecode.server.init').get_status()
    assert(st.running, 'claudecode server not running')
    local B = start('beta', { '--model', 'haiku' })
    local C = start('gamma', { '--model', 'haiku', '--permission-mode', 'default' })
    T.wait(15000, function() return require('claudecode.server.init').get_status().client_count >= 3 end, '3 IDE clients')
    T.note('port %d, %d clients connected', st.port, require('claudecode.server.init').get_status().client_count)

    -- An edit in default permission mode goes through the IDE diff.
    prompt(C, 'Use the Write tool (not Bash) to create a file named ide.txt containing the single line hello. Do nothing else.')
    local diffbuf
    local ok, err = pcall(T.wait, 60000, function()
      for _, b in ipairs(api.nvim_list_bufs()) do
        if api.nvim_buf_is_valid(b) and vim.b[b].claudecode_diff_tab_name then diffbuf = b; return true end
      end
    end, 'IDE diff to open in Neovim')
    if not ok then dump(C); error(err, 0) end
    T.note('diff opened in Neovim: %s', vim.b[diffbuf].claudecode_diff_tab_name)
    require('claudecode.diff')._resolve_diff_as_saved(vim.b[diffbuf].claudecode_diff_tab_name, diffbuf)
    turn(C, 1)
    T.wait(10000, function() return uv.fs_stat(sandbox .. '/ide.txt') end, 'ide.txt written')
    local content = io.open(sandbox .. '/ide.txt'):read('*a')
    assert(content:find('hello'), 'ide.txt content')
    T.eq(#events(B, 'UserPromptSubmit'), 0, 'beta untouched')
  end)

  sessions.close_all()
  pcall(vim.cmd, 'ClaudeCodeStop')
  T.sleep(500)
end)
