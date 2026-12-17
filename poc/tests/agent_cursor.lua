-- Cursor CLI adapter checks, no Cursor needed (and no tokens spent).
-- Run: UP_TEST_APP=ultraprompt-test-cursor poc/tests/run agent_cursor
--
-- The hook payloads and transcript lines below follow cursor-agent
-- 2026.12.15's own code (its hook executor and transcript writer). They are
-- not live recordings: the CLI on this machine wasn't logged in.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h') .. '/lib.lua')
local uv = vim.uv
local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, 'p')
tmp = uv.fs_realpath(tmp)
-- the CLI's own overrides: chats under the config dir, transcripts under the data dir
vim.env.CURSOR_CONFIG_DIR = tmp .. '/cfg'
vim.env.CURSOR_DATA_DIR = tmp .. '/data'

local function write(path, text, mode)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ':h'), 'p')
  local f = assert(io.open(path, mode or 'w'))
  f:write(text)
  f:close()
end

local function read_json(path)
  local f = assert(io.open(path, 'r'))
  local d = vim.json.decode(f:read('*a'))
  f:close()
  return d
end

-- POST one hook payload the way the shim does
local function hook(ev, sid, body)
  local server = require('up.server')
  return T.sh(string.format([[curl -s -o /dev/null -w '%%{http_code}' -H "x-up-token: $TOK" -H "x-up-session: $SID" -H "x-up-event: %s" --data-binary @- %s <<'JSON'
%s
JSON]], ev, server.url('/hook/cursor'), vim.json.encode(body)), { TOK = server.token, SID = sid })
end

-- What every Cursor hook payload carries besides its own fields.
local function payload(ev, t)
  return vim.tbl_extend('force', {
    hook_event_name = ev, conversation_id = 'conv-1', generation_id = 'gen-1', session_id = 'conv-1',
    model = 'gpt-5', cursor_version = '2026.12.15-99da7c2', workspace_roots = { tmp .. '/proj' },
    user_email = 'someone@example.com',
  }, t)
end

local function user_line(text)
  return vim.json.encode({ role = 'user', message = { content = { { type = 'text', text = '<user_query>\n' .. text .. '\n</user_query>' } } } }) .. '\n'
end
local function turn_ended(status) return vim.json.encode({ type = 'turn_ended', status = status }) .. '\n' end

T.run(function()

local agents, cursor = require('up.agents'), require('up.agents.cursor')
local stats, telemetry, events = require('up.stats'), require('up.telemetry'), require('up.events')
stats.setup()
telemetry.start()

T.test('cursor: registered; command picks our id, loads the plugin, strips inherited markers', function()
  T.eq(agents.get('cursor'), cursor, 'built-in adapter')
  local id = require('up.sessions').uuid()
  local cmd = cursor.command({ id = id, cwd = tmp })
  T.eq(table.concat(cmd, ' '), 'cursor-agent --new-session-id ' .. id .. ' --plugin-dir ' .. cursor.PLUGIN, 'new session')
  assert(cursor._watch[id], 'its transcript is watched')
  cmd = cursor.command({ id = id, cwd = tmp, resume = true }, { bin = 'ca', args = { '--model', 'cheap' } })
  T.eq(table.concat(cmd, ' '), 'ca --resume ' .. id .. ' --plugin-dir ' .. cursor.PLUGIN .. ' --model cheap', 'resume + args')
  vim.env.CURSOR_CONVERSATION_ID = 'parent'
  cmd = cursor.command({ id = id, cwd = tmp })
  vim.env.CURSOR_CONVERSATION_ID = nil
  T.eq(table.concat(cmd, ' ', 1, 4), 'env -u CURSOR_CONVERSATION_ID cursor-agent', 'parent session marker unset')
  cursor.unwatch(id)
  T.eq(cursor._watch[id], nil, 'unwatched')
  T.eq(vim.tbl_count(cursor.env({ id = id })), 0, 'no extra env: the shim uses UP_URL / UP_TOKEN / UP_SESSION')
end)

T.test('cursor: the static plugin matches the adapter and is valid for Cursor', function()
  local path = cursor.PLUGIN .. '/hooks/hooks.json'
  T.eq(uv.fs_lstat(path).type, 'file', 'a real file (Cursor refuses symlinked hook files)')
  assert(vim.deep_equal(read_json(path), cursor.hook_file()), 'hooks.json == hook_file() (regenerate it from hook_file())')
  local real = uv.fs_realpath(cursor.PLUGIN)
  assert(#vim.split(real, '/', { trimempty = true }) >= 3, 'not too broad a path for --plugin-dir')
  -- hook steps cursor-agent knows (its hook-step.js); others are dropped silently
  local steps = {}
  for _, s in ipairs({ 'beforeShellExecution', 'beforeMCPExecution', 'afterShellExecution', 'afterMCPExecution',
    'beforeReadFile', 'afterFileEdit', 'stop', 'beforeSubmitPrompt', 'afterAgentResponse', 'afterAgentThought',
    'sessionStart', 'sessionEnd', 'preCompact', 'subagentStart', 'subagentStop', 'preToolUse', 'postToolUse',
    'postToolUseFailure', 'workspaceOpen' }) do steps[s] = true end
  for ev, list in pairs(read_json(path).hooks) do
    assert(steps[ev], 'unknown hook step ' .. ev)
    T.eq(type(list[1].command), 'string', ev .. ' command')
    T.eq(type(list[1].timeout), 'number', ev .. ' timeout (seconds)')
  end
end)

T.test('cursor: the hook command posts the payload, on stdin or as a here-document', function()
  local server = require('up.server')
  local seen = {}
  local fn = events.on('*', function(e) if e.agent == 'cursor' and e.sid == 'shim-sid' then seen[#seen + 1] = { kind = e.kind, raw = e.raw } end end)
  local cmd = read_json(cursor.PLUGIN .. '/hooks/hooks.json').hooks.preToolUse[1].command
  local env = { UP_URL = server.url(''), UP_TOKEN = server.token, UP_SESSION = 'shim-sid' }
  local body = vim.json.encode(payload('preToolUse', { tool_name = 'Read', tool_input = { file_path = '/x/a.txt' }, tool_use_id = 's1' }))
  -- Cursor's two ways to hand over the payload
  local r1 = T.sh(string.format("printf '%%s' '%s' | %s", body, cmd), env)
  local r2 = T.sh(cmd .. " <<'CURSOR_HOOK_EOF'\n" .. body .. '\nCURSOR_HOOK_EOF', env)
  T.eq(r1.code + r2.code, 0, 'always exits 0')
  T.eq(r1.stdout .. r2.stdout, '', 'prints nothing (stdout would be read as the hook decision)')
  T.wait(5000, function() return #seen == 2 end, 'both arrived')
  T.eq(seen[1].kind, 'PreToolUse', 'normalized')
  T.eq(seen[2].raw.tool_name, 'Read', 'tool name')
  events.off('*', fn)
  stats.sessions['shim-sid'] = nil
end)

T.test('cursor: a turn of hooks plus its transcript ends up as the right stats', function()
  local sid = require('up.sessions').uuid()
  local proj = tmp .. '/proj'
  write(proj .. '/old.txt', 'x\n')
  local rec = stats.session(sid)
  local seen = {}
  local fn = events.on('*', function(e) -- raw is dropped once handlers ran: keep it
    if e.sid == sid and e.agent == 'cursor' then seen[#seen + 1] = { kind = e.kind, raw = e.raw, d = e.d } end end)
  -- a live session, as up.sessions would have it
  require('up.sessions').by_id[sid] = { id = sid, cwd = proj }
  cursor.POLL_MS = 50
  cursor.watch({ id = sid, cwd = proj })
  local transcript = cursor.store.transcript(sid, proj)

  hook('sessionStart', sid, payload('sessionStart', { is_background_agent = false, composer_mode = 'agent', transcript_path = transcript }))
  T.wait(3000, function() return rec.model == 'gpt-5' end, 'model from sessionStart')
  write(transcript, user_line('run the tests then add new.txt'), 'a')
  T.wait(3000, function() return rec.b.prompts == 1 end, 'prompt from the transcript')
  T.eq(rec.state, 'busy', 'busy')

  -- a shell command that exits 1: still "success" to Cursor, a failure to us
  hook('preToolUse', sid, payload('preToolUse', { tool_name = 'Shell', tool_input = { command = 'npm test', cwd = proj }, tool_use_id = 't1', cwd = proj }))
  T.wait(3000, function() return rec.tool and rec.tool.name == 'Bash' end, 'Shell -> Bash')
  hook('postToolUse', sid, payload('postToolUse', { tool_name = 'Shell', tool_input = { command = 'npm test', cwd = proj },
    tool_output = vim.json.encode({ output = '1 failing', exitCode = 1 }), duration = 1200, tool_use_id = 't1', cwd = proj }))
  T.wait(3000, function() return rec.b.tests_fail == 1 end, 'failed test run')
  T.eq(rec.b.tool_fail, 1, 'counted as a failed tool')

  -- a new file: Write, with afterFileEdit's edits as the diff
  hook('preToolUse', sid, payload('preToolUse', { tool_name = 'Write', tool_input = { file_path = proj .. '/new.txt', content = 'a\nb\nc\n' }, tool_use_id = 't2' }))
  hook('afterFileEdit', sid, payload('afterFileEdit', { file_path = proj .. '/new.txt', edits = { { old_string = '', new_string = 'a\nb\nc\n' } }, transcript_path = transcript }))
  write(proj .. '/new.txt', 'a\nb\nc\n')
  hook('postToolUse', sid, payload('postToolUse', { tool_name = 'Write', tool_input = { file_path = proj .. '/new.txt', content = 'a\nb\nc\n' },
    tool_output = vim.json.encode({ file_path = proj .. '/new.txt', success = true }), duration = 4, tool_use_id = 't2' }))
  T.wait(3000, function() return rec.b.by_tool.Write end, 'new file -> Write')
  T.eq(rec.b.added, 3, 'lines of the new file')

  -- an existing file: Edit, one line out and two in
  hook('preToolUse', sid, payload('preToolUse', { tool_name = 'Write', tool_input = { file_path = proj .. '/old.txt', content = 'y\nz\n' }, tool_use_id = 't3' }))
  hook('afterFileEdit', sid, payload('afterFileEdit', { file_path = proj .. '/old.txt', edits = { { old_string = 'x', new_string = 'y\nz' } } }))
  hook('postToolUse', sid, payload('postToolUse', { tool_name = 'Write', tool_input = { file_path = proj .. '/old.txt', content = 'y\nz\n' },
    tool_output = '{"success":true}', duration = 3, tool_use_id = 't3' }))
  T.wait(3000, function() return rec.b.by_tool.Edit end, 'existing file -> Edit')
  T.eq(rec.b.added, 5, 'added'); T.eq(rec.b.removed, 1, 'removed'); T.eq(rec.b.files, 2, 'files touched')

  -- a failed read, a grep, an MCP tool
  hook('preToolUse', sid, payload('preToolUse', { tool_name = 'Read', tool_input = { file_path = proj .. '/nope' }, tool_use_id = 't4' }))
  hook('postToolUseFailure', sid, payload('postToolUseFailure', { tool_name = 'Read', tool_input = { file_path = proj .. '/nope' },
    error_message = 'ENOENT', failure_type = 'error', duration = 1, tool_use_id = 't4', is_interrupt = false }))
  T.wait(3000, function() return rec.b.tool_fail == 2 end, 'postToolUseFailure')
  T.eq(rec.last.error, 'ENOENT', 'its error')
  hook('preToolUse', sid, payload('preToolUse', { tool_name = 'Grep', tool_input = { pattern = 'TODO', file_path = proj }, tool_use_id = 't5' }))
  hook('preToolUse', sid, payload('preToolUse', { tool_name = 'MCP:search', tool_input = { q = 'x' }, tool_use_id = 't6', mcp_server_name = 'docs' }))
  T.wait(3000, function() return rec.tool and rec.tool.name == 'mcp__docs__search' end, 'MCP tool named like Claude')
  local grep = vim.tbl_filter(function(e) return e.raw and e.raw.tool_use_id == 't5' end, seen)[1]
  T.eq(grep.raw.tool_input.path, proj, 'Grep takes `path`')

  write(transcript, vim.json.encode({ role = 'assistant', message = { content = { { type = 'text', text = 'done' } } } }) .. '\n' .. turn_ended('success'), 'a')
  T.wait(3000, function() return rec.state == 'done' end, 'turn end from the transcript')
  T.eq(rec.b.turns, 1, 'one turn')

  hook('sessionEnd', sid, payload('sessionEnd', { reason = 'user_exit', final_status = 'user_exit', duration_ms = 9000 }))
  T.wait(3000, function() return rec.state == 'exited' end, 'sessionEnd')
  T.eq(cursor._watch[sid], nil, 'transcript no longer watched')
  -- privacy: the payloads' email never reaches the bus
  for _, e in ipairs(seen) do
    assert(not vim.inspect({ e.raw, e.d }):find('someone@example.com', 1, true), e.kind .. ' leaked the email')
  end
  events.off('*', fn)
  require('up.sessions').by_id[sid] = nil
end)

T.test('cursor: hooks that report turns themselves win over the transcript', function()
  local sid = require('up.sessions').uuid()
  local proj = tmp .. '/proj'
  local rec = stats.session(sid)
  require('up.sessions').by_id[sid] = { id = sid, cwd = proj }
  cursor.watch({ id = sid, cwd = proj })
  hook('beforeSubmitPrompt', sid, payload('beforeSubmitPrompt', { prompt = 'hi', attachments = {} }))
  T.wait(3000, function() return rec.b.prompts == 1 end, 'prompt from the hook')
  write(cursor.store.transcript(sid, proj), user_line('hi'), 'a')
  T.sleep(300)
  T.eq(rec.b.prompts, 1, 'not counted twice')
  hook('stop', sid, payload('stop', { status = 'completed', loop_count = 0, input_tokens = 1200, output_tokens = 300 }))
  T.wait(3000, function() return rec.state == 'done' end, 'stop hook')
  T.eq(rec.b.tok_in, 1200, 'input tokens'); T.eq(rec.b.tok_out, 300, 'output tokens')
  hook('stop', sid, payload('stop', { status = 'aborted', loop_count = 0 }))
  T.wait(3000, function() return rec.b.interrupts == 1 end, 'aborted -> Interrupt')
  -- a hook naming another transcript moves the watch there
  hook('sessionStart', sid, payload('sessionStart', { transcript_path = tmp .. '/elsewhere.jsonl' }))
  T.wait(3000, function() return cursor._watch[sid] and cursor._watch[sid].path == tmp .. '/elsewhere.jsonl' end, 'watch moved')
  cursor.unwatch(sid)
  require('up.sessions').by_id[sid] = nil
end)

T.test('cursor: a resumed chat is followed from its end; a gone session stops the watch', function()
  local sid = require('up.sessions').uuid()
  local proj = tmp .. '/proj'
  local rec = stats.session(sid)
  local path = cursor.store.transcript(sid, proj)
  write(path, user_line('old prompt') .. turn_ended('success'))
  require('up.sessions').by_id[sid] = { id = sid, cwd = proj }
  cursor.watch({ id = sid, cwd = proj })
  T.sleep(200)
  T.eq(rec.b.prompts, 0, 'old turns not replayed')
  write(path, user_line('new') .. '{"role":"assi', 'a')
  T.wait(3000, function() return rec.b.prompts == 1 end, 'new prompt')
  write(path, 'stant","message":{"content":[]}}\n' .. turn_ended('error'), 'a')
  T.wait(3000, function() return rec.state == 'error' end, 'a line split across two writes; error -> StopFailure')
  require('up.sessions').by_id[sid].exited = true
  T.wait(3000, function() return cursor._watch[sid] == nil end, 'stopped when the session exited')
  require('up.sessions').by_id[sid] = nil
end)

T.test('cursor: the store lists, finds and reads chats', function()
  local st = cursor.store
  local chats = tmp .. '/cfg/chats'
  local now = os.time() * 1000
  local A, B, C, D, E = 'aaaaaaaa-0000-4000-8000-000000000001', 'bbbbbbbb-0000-4000-8000-000000000002',
    'cccccccc-0000-4000-8000-000000000003', 'dddddddd-0000-4000-8000-000000000004', 'eeeeeeee-0000-4000-8000-000000000005'
  local pa, pb = tmp .. '/projA', tmp .. '/projB'
  vim.fn.mkdir(pa, 'p'); vim.fn.mkdir(pb, 'p')
  local function meta(hash, id, t) write(chats .. '/' .. hash .. '/' .. id .. '/meta.json', vim.json.encode(vim.tbl_extend('force', { schemaVersion = 1 }, t))) end
  meta('h1', A, { createdAtMs = now - 9000, updatedAtMs = now - 1000, hasConversation = true, title = 'Fix the bug', cwd = pa })
  meta('h2', B, { createdAtMs = now - 9000, updatedAtMs = now - 5000, hasConversation = true, title = 'New Agent', cwd = pb })
  meta('h2', C, { createdAtMs = now, hasConversation = false, cwd = pb })
  meta('h2', D, { createdAtMs = now, hasConversation = true, isSubagent = true, cwd = pb })
  write(chats .. '/h2/' .. E .. '/store.db', '')
  write(st.transcript(B, pb), user_line('add   tests\nplease') .. turn_ended('success'))

  local list = st.list()
  T.eq(#list, 2, 'chats with a conversation (not empty, not subagents)')
  T.eq(list[1].id, A, 'newest first'); T.eq(list[1].cwd, pa, 'cwd'); T.eq(list[1].title, 'Fix the bug', 'title')
  T.eq(list[2].title, nil, 'placeholder title dropped'); T.eq(list[2].first, 'add tests please', 'first prompt from the transcript')
  T.eq(list[1].mtime, math.floor((now - 1000) / 1000), 'mtime from updatedAtMs')
  T.eq(#st.list({ cwd = pb }), 1, 'only this project'); T.eq(#st.list({ limit = 1 }), 1, 'limit')
  T.eq(st.find(A), chats .. '/h1/' .. A .. '/meta.json', 'find')
  T.eq(st.find(C), nil, 'nothing to resume without a conversation')
  T.eq(st.find(E), nil, 'no meta.json')
  T.eq(st.find('ffffffff-0000-4000-8000-000000000000'), nil, 'unknown id')
  T.eq(st.read(st.find(A)).id, A, 'read')
  T.eq(st.in_use(A), false, 'no cursor-agent runs it')
  local r = require('up.resume').list({ agent = 'cursor' })
  T.eq(#r, 2, 'resume picker sees them'); T.eq(r[1].agent, 'cursor', 'tagged')
  T.eq(st.slug('/Users/me/my_app.v2/'), 'Users-me-my-app-v2', 'project slug')
end)

T.test('cursor: approval prompts on screen and its desktop notifications', function()
  assert(cursor.asking({ 'some output', '  Run this command?', '  > Run (once)' }), 'approval on screen')
  assert(not cursor.asking({ 'Run this later', 'done' }), 'nothing asked')
  local e = cursor.osc('\27]777;notify;Cursor;Cursor needs your input')
  T.eq(e[1] and e[1].raw.notification_type, 'permission_prompt', 'OSC 777 (ghostty, warp)')
  T.eq(#cursor.osc('\27]9;Cursor needs your input: npm test'), 1, 'OSC 9 (iTerm2)')
  T.eq(#cursor.osc('\27]99;i=cursor:e=1:p=body;' .. vim.base64.encode('Cursor needs your input')), 1, 'OSC 99 (kitty)')
  T.eq(#cursor.osc('\27]9;Cursor is waiting for you'), 0, 'turn done: the transcript says so already')
  T.eq(#cursor.osc('\27]9;4;1;50'), 0, 'progress, not a notification')
end)

end)
