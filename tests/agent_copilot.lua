-- GitHub Copilot CLI adapter checks, no Copilot needed (and no tokens spent).
-- Run: UP_TEST_APP=ultraprompt-test-copilot tests/run agent_copilot
--
-- The hook payloads below were recorded from copilot 1.0.128 (paths shortened).
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h') .. '/lib.lua')
local uv = vim.uv
local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, 'p')

local function fresh()
  local sessions = require('up.sessions')
  sessions.close_all()
  sessions.list, sessions.cur, sessions.by_id = {}, 0, {}
end

local function write(path, text)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ':h'), 'p')
  local f = assert(io.open(path, 'w'))
  f:write(text)
  f:close()
end

local function read_json(path)
  local f = assert(io.open(path, 'r'))
  local d = vim.json.decode(f:read('*a'))
  f:close()
  return d
end

-- ---- recorded payloads (one turn each) -----------------------------------------

local CWD = '/tmp/up-copilot-work'
local function claude_shaped(ev, t) return vim.tbl_extend('force', { hook_event_name = ev, session_id = 'cp-sid', cwd = CWD }, t) end
local PATCH_ADD = '*** Begin Patch\n*** Add File: b.txt\n+alpha\n+beta\n*** End Patch\n'
local PATCH_UPDATE = '*** Begin Patch\n*** Update File: b.txt\n@@\n alpha\n-beta\n+gamma\n*** End Patch\n'

local RECORDED = {
  -- 1: one shell command, asked for permission
  { 'SessionStart', claude_shaped('SessionStart', { source = 'new', initial_prompt = 'Run exactly this one shell command' }) },
  { 'UserPromptSubmit', claude_shaped('UserPromptSubmit', { prompt = 'Run exactly this one shell command and nothing else: echo hello-up > a.txt && cat a.txt' }) },
  { 'PreToolUse', claude_shaped('PreToolUse', { tool_use_id = 'call_1', tool_name = 'Bash',
    tool_input = { command = 'echo hello-up > a.txt && cat a.txt', description = 'Write a.txt and print its contents' } }) },
  { 'Notification', { sessionId = 'cp-sid', cwd = CWD, message = 'Run command: echo hello-up > a.txt && cat a.txt',
    title = 'Permission needed', hook_event_name = 'Notification', notification_type = 'permission_prompt' } },
  { 'PostToolUse', claude_shaped('PostToolUse', { tool_use_id = 'call_1', tool_name = 'Bash',
    tool_input = { command = 'echo hello-up > a.txt && cat a.txt' },
    tool_result = { result_type = 'success', text_result_for_llm = 'hello-up\n<shellId: 0 completed with exit code 0>' } }) },
  { 'Stop', claude_shaped('Stop', { stop_reason = 'end_turn', stop_hook_active = false }) },
  -- 2: create a file, then edit it (apply_patch: tool_input is the patch text)
  { 'UserPromptSubmit', claude_shaped('UserPromptSubmit', { prompt = 'create b.txt, then edit it' }) },
  { 'PreToolUse', claude_shaped('PreToolUse', { tool_use_id = 'custom_call_2', tool_name = 'Edit', tool_input = PATCH_ADD }) },
  { 'PostToolUse', claude_shaped('PostToolUse', { tool_use_id = 'custom_call_2', tool_name = 'Edit', tool_input = PATCH_ADD,
    tool_result = { result_type = 'success', text_result_for_llm = 'Added 1 file(s): ' .. CWD .. '/b.txt' } }) },
  { 'PreToolUse', claude_shaped('PreToolUse', { tool_use_id = 'custom_call_3', tool_name = 'Edit', tool_input = PATCH_UPDATE }) },
  { 'PostToolUse', claude_shaped('PostToolUse', { tool_use_id = 'custom_call_3', tool_name = 'Edit', tool_input = PATCH_UPDATE,
    tool_result = { result_type = 'success', text_result_for_llm = 'Modified 1 file(s): ' .. CWD .. '/b.txt' } }) },
  { 'Stop', claude_shaped('Stop', { stop_reason = 'end_turn' }) },
  -- 3: a command that fails (exit code 1 is still result_type 'success')
  { 'UserPromptSubmit', claude_shaped('UserPromptSubmit', { prompt = 'ls /nonexistent-up-dir' }) },
  { 'PreToolUse', claude_shaped('PreToolUse', { tool_use_id = 'call_4', tool_name = 'Bash', tool_input = { command = 'ls /nonexistent-up-dir' } }) },
  { 'PostToolUse', claude_shaped('PostToolUse', { tool_use_id = 'call_4', tool_name = 'Bash', tool_input = { command = 'ls /nonexistent-up-dir' },
    tool_result = { result_type = 'success', text_result_for_llm = 'ls: /nonexistent-up-dir: No such file or directory\n<shellId: 1 completed with exit code 1>' } }) },
  { 'Stop', claude_shaped('Stop', { stop_reason = 'end_turn' }) },
  { 'SessionEnd', claude_shaped('SessionEnd', { reason = 'user_exit' }) },
}

-- A pretend `copilot`: runs every hook command from the --plugin-dir it is
-- given (our static hooks.json, unchanged) with the recorded payloads on
-- stdin, the way Copilot runs command hooks, then waits.
local function fake_copilot()
  local fixtures = tmp .. '/recorded.json'
  write(fixtures, vim.json.encode(RECORDED))
  local lua = tmp .. '/fake_copilot.lua'
  write(lua, [==[
local plugin
for i, a in ipairs(arg) do if a == '--plugin-dir' then plugin = arg[i + 1] end end
local hooks = vim.json.decode(io.open(plugin .. '/hooks/hooks.json'):read('*a')).hooks
for _, rec in ipairs(vim.json.decode(io.open(os.getenv('FAKE_RECORDED')):read('*a'))) do
  for _, h in ipairs(hooks[rec[1]] or {}) do
    local r = vim.system({ 'bash', '-c', h.bash }, { stdin = vim.json.encode(rec[2]) }):wait()
    io.stdout:write(rec[1], ' -> exit ', r.code, '\n')
  end
end
io.stdout:write('FAKE DONE\n')
vim.wait(60000, function() return false end)
]==])
  local bin = tmp .. '/copilot'
  write(bin, '#!/bin/sh\nexec nvim --clean -l "' .. lua .. '" "$@"\n')
  uv.fs_chmod(bin, tonumber('755', 8))
  return bin, fixtures
end

T.run(function()

local agents = require('up.agents')
local copilot = agents.get('copilot')

T.test('copilot: registered as a built-in agent', function()
  assert(copilot, 'up.agents.copilot loaded')
  T.eq(copilot.label, 'Copilot CLI', 'label')
  T.eq(copilot.bin, 'copilot', 'bin')
  assert(vim.tbl_contains(agents.order, 'copilot'), 'in the picker order')
  assert(copilot.store and copilot.normalize, 'has a store and normalize()')
end)

T.test('copilot: command() for new and resumed sessions, env() for OTel', function()
  local new = copilot.command({ id = 'aaaa-1', cwd = tmp, resume = false }, { args = { '--model', 'auto' } })
  T.eq(table.concat(new, ' '), 'copilot --session-id aaaa-1 --plugin-dir ' .. copilot.PLUGIN .. ' --model auto', 'new session')
  -- --session-id also resumes a saved session (verified with copilot 1.0.128)
  local res = copilot.command({ id = 'aaaa-2', cwd = tmp, resume = true }, { bin = '/x/copilot' })
  T.eq(table.concat(res, ' '), '/x/copilot --session-id aaaa-2 --plugin-dir ' .. copilot.PLUGIN, 'resume')
  local saved = vim.env.OTEL_RESOURCE_ATTRIBUTES
  vim.env.OTEL_RESOURCE_ATTRIBUTES = nil
  T.eq(copilot.env({ id = 'aaaa-1' }).OTEL_RESOURCE_ATTRIBUTES, 'session.id=aaaa-1', 'metrics tagged with our id')
  vim.env.OTEL_RESOURCE_ATTRIBUTES = 'team=x'
  T.eq(copilot.env({ id = 'aaaa-1' }).OTEL_RESOURCE_ATTRIBUTES, 'team=x,session.id=aaaa-1', "the user's own attributes kept")
  vim.env.OTEL_RESOURCE_ATTRIBUTES = saved
end)

T.test('copilot: the static plugin matches the hook shim', function()
  local manifest = read_json(copilot.PLUGIN .. '/plugin.json')
  T.eq(manifest.name, 'ultraprompt', 'plugin name')
  local file = read_json(copilot.PLUGIN .. '/hooks/hooks.json')
  assert(vim.deep_equal(file, copilot.hook_file()), 'hooks.json is out of date: regenerate it from copilot.hook_file()')
  for ev, hs in pairs(file.hooks) do
    T.eq(hs[1].bash, require('up.telemetry').hook_shim('copilot', ev), ev .. ' runs the shim')
  end
  assert(file.hooks.PermissionRequest == nil, 'no hook on permissionRequest (it can decide calls)')
end)

T.test('copilot: apply_patch text becomes file + diff', function()
  local p = copilot.parse_patch(PATCH_UPDATE)
  T.eq(p.files[1], 'b.txt', 'file'); T.eq(#p.diff, 2, 'two diff lines'); T.eq(p.only_adds, false, 'an update')
  local add = copilot.parse_patch(PATCH_ADD)
  T.eq(add.only_adds, true, 'only adds'); T.eq(#add.added, 2, 'added lines')
  -- camelCase events and Copilot's own tool names
  local ev = copilot.normalize({ hookName = 'permissionRequest', toolName = 'bash', toolInput = { command = 'ls' } }, { headers = {} })
  T.eq(#ev, 0, 'permissionRequest is not a wait')
  ev = copilot.normalize({ tool_name = 'edit', tool_input = { path = 'x.lua', old_str = 'a\nb', new_str = 'c' }, cwd = '/w' },
    { headers = { ['x-up-event'] = 'PostToolUse' } })
  T.eq(ev[1].raw.tool_name, 'Edit', 'edit -> Edit')
  T.eq(ev[1].raw.tool_input.file_path, '/w/x.lua', 'path -> absolute file_path')
  local diff = require('up.telemetry').diff_size(ev[1].raw)
  T.eq(diff.added, 1, 'added'); T.eq(diff.removed, 2, 'removed')
  ev = copilot.normalize({ hook_event_name = 'PreToolUse', tool_name = 'ask_user', tool_input = {} }, { headers = {} })
  T.eq(ev[2] and ev[2].raw.notification_type, 'agent_needs_input', 'ask_user: needs you')
  ev = copilot.normalize({ hook_event_name = 'Stop', stop_reason = 'user_cancelled' }, { headers = {} })
  T.eq(ev[1].kind, 'Interrupt', 'a cancelled turn is an interrupt')
  ev = copilot.normalize({ hook_event_name = 'ErrorOccurred', recoverable = true }, { headers = {} })
  T.eq(#ev, 0, 'recoverable errors are not a failed turn')
  ev = copilot.normalize({ hook_event_name = 'ErrorOccurred', recoverable = false, error = { message = 'boom' } }, { headers = {} })
  T.eq(ev[1].kind, 'StopFailure', 'fatal error'); T.eq(ev[1].raw.error, 'boom', 'its message')
end)

T.test('copilot: recorded hooks through the static plugin become stats (busy, needs you, done)', function()
  local stats, sessions, events = require('up.stats'), require('up.sessions'), require('up.events')
  stats.setup()
  fresh()
  local bin = fake_copilot()
  local states, sid = {}, nil
  local on_state = events.on('up.state', function(e) if e.sid == sid then states[#states + 1] = e.d.state end end)
  local s = sessions.new({ agent = 'copilot', bin = bin, cwd = tmp, name = 'cp', env = { FAKE_RECORDED = tmp .. '/recorded.json' } })
  sid = s.id
  T.eq(s.agent, 'copilot', 'session knows its agent')
  local ended = false
  local on_end = events.on('SessionEnd', function(e) if e.sid == sid then ended = true end end)
  T.wait(15000, function() return ended and stats.sessions[sid].state == 'idle' end, 'all hooks arrived')
  events.off('SessionEnd', on_end)
  -- the conversation ended but the program still runs (/resume, /clear): not exited until it is
  vim.fn.jobstop(s.job)
  T.wait(3000, function() return stats.sessions[sid].state == 'exited' end, 'exited with its process')
  events.off('up.state', on_state)
  local b = stats.sessions[sid].b
  T.eq(b.prompts, 3, 'prompts'); T.eq(b.turns, 3, 'turns')
  T.eq(b.tools, 4, 'tools'); T.eq(b.bash, 2, 'shell commands'); T.eq(b.tool_fail, 1, 'exit code 1 is a failure')
  T.eq(b.perm_asks, 1, 'one permission prompt')
  T.eq(b.added, 3, 'lines added (create 2 + edit 1)'); T.eq(b.removed, 1, 'lines removed')
  T.eq(b.files, 1, 'one file touched')
  T.eq(b.by_tool.Write and b.by_tool.Write.n, 1, 'Add File -> Write')
  T.eq(b.by_tool.Edit and b.by_tool.Edit.n, 1, 'Update File -> Edit')
  T.eq(table.concat(states, ' '), 'busy waiting busy done busy done busy done idle exited', 'state sequence')
  T.note('states: %s', table.concat(states, ' '))
  fresh()
end)

T.test('copilot: the session store (list, read, find, in_use) honors COPILOT_HOME', function()
  local home = tmp .. '/copilot-home'
  local root = home .. '/session-state'
  local function session(id, cwd, name, prompt, age)
    write(root .. '/' .. id .. '/workspace.yaml', table.concat({
      'id: ' .. id, 'cwd: ' .. cwd, 'client_name: github/cli', name and ('name: ' .. name) or 'user_named: false', 'summary_count: 0', '' }, '\n'))
    local ev = { vim.json.encode({ type = 'session.start', data = { sessionId = id, context = { cwd = cwd } } }) }
    if prompt then ev[2] = vim.json.encode({ type = 'user.message', data = { content = prompt, transformedContent = '<x>' .. prompt } }) end
    local p = root .. '/' .. id .. '/events.jsonl'
    write(p, table.concat(ev, '\n') .. '\n')
    local t = os.time() - age
    uv.fs_utime(p, t, t)
  end
  session('11111111-0000-4000-8000-000000000001', '/proj/a', '"Fix: the build"', 'fix   the\nbuild', 100)
  session('11111111-0000-4000-8000-000000000002', '/proj/b', nil, 'add tests', 50)
  session('11111111-0000-4000-8000-000000000003', '/proj/a', nil, nil, 10) -- never got a prompt
  vim.fn.mkdir(root .. '/11111111-0000-4000-8000-000000000004', 'p') -- launched, nothing saved
  local saved = vim.env.COPILOT_HOME
  vim.env.COPILOT_HOME = home
  local st = copilot.store
  local list = st.list()
  T.eq(#list, 2, 'sessions with a prompt')
  T.eq(list[1].id, '11111111-0000-4000-8000-000000000002', 'newest first')
  T.eq(list[2].title, 'Fix: the build', 'quoted YAML name')
  T.eq(list[2].first, 'fix the build', 'first prompt, whitespace squashed')
  T.eq(list[2].cwd, '/proj/a', 'cwd from workspace.yaml')
  T.eq(#st.list({ cwd = '/proj/a' }), 1, 'cwd filter')
  T.eq(#st.list({ limit = 1 }), 1, 'limit')
  assert(st.find('11111111-0000-4000-8000-000000000002'), 'find a saved session')
  T.eq(st.find('11111111-0000-4000-8000-000000000004'), nil, 'nothing saved: nothing to resume')
  T.eq(require('up.resume').find('11111111-0000-4000-8000-000000000001', 'copilot'), st.find('11111111-0000-4000-8000-000000000001'), 'up.resume asks the adapter')
  -- in use: Copilot's inuse.<pid>.lock, only while that process lives
  local dir = root .. '/11111111-0000-4000-8000-000000000001'
  T.eq(st.in_use('11111111-0000-4000-8000-000000000001'), false, 'no lock')
  write(dir .. '/inuse.999999.lock', '999999')
  T.eq(st.in_use('11111111-0000-4000-8000-000000000001'), false, 'stale lock')
  write(dir .. '/inuse.' .. uv.os_getpid() .. '.lock', tostring(uv.os_getpid()))
  T.eq(st.in_use('11111111-0000-4000-8000-000000000001'), true, 'live lock')
  vim.env.COPILOT_HOME = saved
end)

end)
