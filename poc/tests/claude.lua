-- Proof-of-concept checks against the real interactive `claude` (haiku, a few
-- tiny prompts). Run: poc/tests/run claude
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h') .. '/lib.lua')
local api = vim.api
local uv = vim.uv
local sessions = require('up.sessions')
local tel = require('up.telemetry')
local bus = require('up.events')
local stats = require('up.stats')
vim.o.columns, vim.o.lines = 160, 50

-- everything that arrives on the event bus, with the full hook payloads
local LOG = {}
bus.on('*', function(e) LOG[#LOG + 1] = { kind = e.kind, sid = e.sid, src = e.src, d = e.d, msg = e.raw or e.d, t = uv.hrtime() } end)

-- Sandbox folder for test files (trust approved by the user for this folder).
local root = require('up').root
local sandbox = root .. '/.sandbox'
vim.fn.mkdir(sandbox, 'p')
local debug_log = sandbox .. '/alpha-debug.log'
for _, p in ipairs({ debug_log, sandbox .. '/poc.txt', sandbox .. '/ide.txt' }) do os.remove(p) end

local function events(s, name)
  local out = {}
  for _, e in ipairs(LOG) do
    if e.sid == s.id and e.kind == name then out[#out + 1] = e end
  end
  return out
end
local function kinds(s)
  local seen, out = {}, {}
  for _, e in ipairs(LOG) do
    if e.sid == s.id and not seen[e.kind] then seen[e.kind] = true; out[#out + 1] = e.kind end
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
    T.out('---- screen ----\n' .. screen(s):gsub('\n+$', '') .. '\n---- events: ' .. table.concat(kinds(s), ' ') .. ' · job ' .. tostring(s.job) .. ' exit ' .. tostring(s.exit_code))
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
  T.out('---- ' .. s.name .. ' screen ----\n' .. screen(s):gsub('\n+$', ''):sub(-2500) .. '\n---- events: ' .. table.concat(kinds(s), ' '))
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
    T.eq(stats.sessions[A.id].b.prompts, 1, 'stats counted the prompt')
    T.wait(5000, function() return screen(A):lower():find('pong') end, 'reply on screen')
  end)

  T.test('claude: our HTTP hooks are accepted and run alongside your own hooks', function()
    local log = io.open(debug_log):read('*a')
    local bad = {}
    for l in log:gmatch('[^\n]+') do
      if (l:find('[Ii]nvalid') or l:find('[Ss]chema')) and (l:find('hook') or l:find('setting')) then bad[#bad + 1] = l:sub(1, 200) end
    end
    if #bad > 0 then T.note('debug log: %s', table.concat(bad, ' | ')) end
    T.eq(#bad, 0, 'settings/hook errors in the debug log')
    assert(#events(A, 'SessionStart') > 0, 'our SessionStart hook did not arrive')
    assert(log:find('agent%-toolkit'), 'your own SessionStart hook did not run')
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
    assert(#writes > 0, 'no Write PostToolUse; saw ' .. table.concat(kinds(A), ' '))
    local d = tel.diff_size(writes[1].msg)
    assert(d and d.added == 3, 'expected +3, got ' .. vim.inspect(d))
    T.eq(stats.sessions[A.id].b.added, 3, 'stats lines added')
    T.eq(stats.sessions[A.id].b.files, 1, 'stats files touched')
    assert(#events(A, 'PreToolUse') > 0, 'no PreToolUse')
  end)

  T.test('claude: permission prompt is tracked (wait time), and a failing command too', function()
    prompt(A, 'Run exactly this shell command and nothing else: touch /definitely/not/here/ultraprompt.txt')
    local ok, err = pcall(T.wait, 60000, function() return #events(A, 'PermissionRequest') > 0 end, 'PermissionRequest')
    if not ok then dump(A); error(err, 0) end
    T.eq(stats.sessions[A.id].state, 'waiting', 'card shows NEEDS YOU')
    T.wait(15000, function() return screen(A):find('Do you want to proceed') end, 'permission dialog on screen')
    T.sleep(700)
    sessions.send_keys(A, '<CR>') -- 1. Yes
    turn(A, 3, 60000)
    local b = stats.sessions[A.id].b
    T.eq(b.perm_asks, 1, 'asks')
    assert(b.perm_wait_ms > 300, 'wait time ' .. b.perm_wait_ms)
    local fails = events(A, 'PostToolUseFailure')
    T.note('permission wait %.1fs; failures seen: %d; PermissionDenied: %d', b.perm_wait_ms / 1000, #fails, #events(A, 'PermissionDenied'))
    if #fails > 0 then T.note('failure payload keys: %s', table.concat(vim.tbl_keys(fails[1].msg), ', ')) end
    assert(#fails > 0 and b.tool_fail >= 1, 'failing command not counted as a failure')
  end)

  T.test('claude: OpenTelemetry delivers API requests, tokens and cost', function()
    local ok, err = pcall(T.wait, 15000, function()
      local b = stats.sessions[A.id].b
      return b.api > 0 and b.cost > 0 and #events(A, 'claude_code.token.usage') > 0
    end, 'otel api_request + token metric')
    local b = stats.sessions[A.id].b
    T.note('api requests %d · $%.4f · tokens in %d out %d cache read %d · avg ttft %dms', b.api, b.cost, b.tok_in, b.tok_out, b.tok_cache_read, b.ttft_ms / math.max(1, b.api))
    T.note('event kinds seen: %s', table.concat(kinds(A), ' '))
    if not ok then error(err, 0) end
    assert(stats.sessions[A.id].ctx, 'context window % from the status line')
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

T.test('resume: an existing session continues here with the same id (no prompt, free)', function()
  local R, events, stats = require('up.resume'), require('up.events'), require('up.stats')
  local target
  for _, s in ipairs(R.list({ limit = 60 })) do
    if s.cwd:find('%.sandbox$') then target = s break end
  end
  assert(target, 'no sandbox session to resume (run this suite once first)')
  local starts = {}
  local function on(e) starts[#starts + 1] = e end
  events.on('SessionStart', on)
  local s = R.open(target)
  T.eq(s.id, target.id, 'keeps the transcript id')
  T.wait(30000, function() return #starts > 0 end, 'SessionStart hook')
  events.off('SessionStart', on)
  T.eq(starts[1].sid, target.id, 'hooks report the resumed id')
  T.eq(starts[1].d.source, 'resume', 'source')
  T.wait(20000, function() return stats.sessions[target.id] and stats.sessions[target.id].ctx end, 'status line on its card')
  pcall(vim.fn.jobstop, s.job)
end)

end)
