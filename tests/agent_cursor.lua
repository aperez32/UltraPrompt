-- Cursor CLI adapter checks, no Cursor needed (and no tokens spent).
-- Run: UP_TEST_APP=ultraprompt-test-cursor tests/run agent_cursor
--
-- The hook payloads, transcript lines and screen text below were recorded
-- live from cursor-agent 2026.12.15 run through ULTRAPROMPT (email, home and
-- project paths swapped for test ones). Grep / MCP payloads and the OSC
-- notifications weren't seen live: those follow the CLI's own code.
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

-- What every recorded hook payload carries besides its own fields. Our id is
-- the chat's id (--new-session-id), so conversation_id / session_id are ours;
-- 'default' is the Auto model. Tool hooks also carry transcript_path.
local function payload(ev, sid, t)
  return vim.tbl_extend('force', {
    hook_event_name = ev, conversation_id = sid, session_id = sid, generation_id = '5d5041a8-9363-4925-8428-3f8bd80e97b2',
    model = 'default', cursor_version = '2026.12.15-99da7c2', workspace_roots = { tmp .. '/proj' },
    user_email = 'someone@example.com',
  }, t)
end

-- Transcript lines as the CLI writes them.
local function user_line(text)
  return vim.json.encode({ role = 'user', message = { content = { { type = 'text',
    text = '<timestamp>Thursday, Dec 17, 2026, 5:22 PM (UTC-5)</timestamp>\n<user_query>\n' .. text .. '\n</user_query>' } } } }) .. '\n'
end
local function assistant_line(text, tool)
  local content = { { type = 'text', text = text } }
  if tool then content[2] = { type = 'tool_use', name = tool.name, input = tool.input } end
  return vim.json.encode({ role = 'assistant', message = { content = content } }) .. '\n'
end
local function turn_ended(status, err) return vim.json.encode({ type = 'turn_ended', status = status, error = err }) .. '\n' end
local FREE = 'Model unavailable on Free Free includes Grok 4.7, Grok 4.6, and Auto with fixed settings. Switch to an included model to continue.'

-- The bottom of the terminal while Cursor asks about a shell command.
local APPROVAL = {
  [[  $ date && printf 'one\ntwo\nthree\n' > notes.txt && ls missing_dir; echo "exit:$?" Waiting for approval...]],
  string.rep('─', 60),
  [[ $  date && printf 'one\ntwo\nthree\n' > notes.txt && ls missing_dir; echo "exit:$?" in .]],
  ' Run this command?',
  ' Not in allowlist: date, echo, printf',
  '  → Run (once) (y)',
  '    Add Shell(date), Shell(printf), Shell(echo) to allowlist? (tab)',
  '    Run Everything (shift+tab)',
  '    Skip & tell the agent what to do instead (esc or n)',
}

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
  local body = vim.json.encode(payload('preToolUse', 'shim-sid', { tool_name = 'Read', tool_input = { file_path = '/x/a.txt' }, tool_use_id = 's1' }))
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

-- A live session as up.sessions has it, with a terminal buffer to read.
local function live_session(sid, proj)
  local buf = vim.api.nvim_create_buf(false, true)
  require('up.sessions').by_id[sid] = { id = sid, cwd = proj, buf = buf }
  return buf
end
local function gone(sid)
  local s = require('up.sessions').by_id[sid]
  if s and s.buf then pcall(vim.api.nvim_buf_delete, s.buf, { force = true }) end
  require('up.sessions').by_id[sid] = nil
  cursor.unwatch(sid)
end

-- Two recorded turns: a shell command that needed approval, then an edit, a
-- new file and a failing command at once (Cursor runs them in parallel).
T.test('cursor: two recorded turns end up as the right stats', function()
  local sid = require('up.sessions').uuid()
  local proj = tmp .. '/proj'
  local rec = stats.session(sid)
  local seen = {}
  local fn = events.on('*', function(e) -- raw is dropped once handlers ran: keep it
    if e.sid == sid and e.agent == 'cursor' then seen[#seen + 1] = { kind = e.kind, raw = e.raw, d = e.d } end end)
  local buf = live_session(sid, proj)
  cursor.POLL_MS = 50
  cursor.watch({ id = sid, cwd = proj })
  local transcript = cursor.store.transcript(sid, proj)
  local P = function(ev, t) return payload(ev, sid, vim.tbl_extend('keep', t, { transcript_path = transcript })) end

  -- sessionStart: no transcript_path, the model as asked for
  hook('sessionStart', sid, payload('sessionStart', sid, { is_background_agent = false, model = 'gpt-5.3-codex-low', generation_id = sid }))
  T.wait(3000, function() return rec.model == 'gpt-5.3-codex-low' end, 'model from sessionStart')

  -- turn 1: the prompt is in the transcript before the first tool call
  local prompt1 = 'Run date, then create notes.txt with lines one two three, then run: ls missing_dir'
  write(transcript, user_line(prompt1))
  T.wait(3000, function() return rec.b.prompts == 1 end, 'prompt from the transcript')
  T.eq(rec.state, 'busy', 'busy')
  local cmd1 = [[date && printf 'one\ntwo\nthree\n' > notes.txt && ls missing_dir; echo "exit:$?"]]
  local shell1 = { command = cmd1, timeout = 30000, cwd = '' }
  hook('preToolUse', sid, P('preToolUse', { tool_name = 'Shell', tool_input = shell1, cwd = '', tool_use_id = 'acfc0826-1d7e-42c0-a6d8-d2c2a2099131' }))
  T.wait(3000, function() return rec.tool and rec.tool.name == 'Bash' end, 'Shell -> Bash')
  -- preToolUse came first; then Cursor asks, on screen only
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.list_extend({ 'Cursor Agent', '' }, APPROVAL))
  T.wait(3000, function() return rec.state == 'waiting' end, 'approval on screen -> waiting')
  T.eq(rec.waiting_for, 'Bash', 'waiting for the shell call'); T.eq(rec.b.perm_asks, 1, 'one ask')
  T.sleep(200)
  T.eq(rec.b.perm_asks, 1, 'the same question is reported once')
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '  $ ' .. cmd1 .. ' 24s', '  → Add a follow-up' })
  hook('postToolUse', sid, P('postToolUse', { tool_name = 'Shell', tool_input = shell1, cwd = '', duration = 23042.331,
    tool_output = vim.json.encode({ output = 'Thu Dec 17 17:22:32 EST 2026\nexit:1\nls: missing_dir: No such file or directory\n', exitCode = 0 }),
    tool_use_id = 'acfc0826-1d7e-42c0-a6d8-d2c2a2099131' }))
  T.wait(3000, function() return rec.b.bash == 1 end, 'shell call done')
  T.eq(rec.state, 'busy', 'approved: busy again')
  assert(rec.b.perm_wait_ms > 0, 'time spent waiting')
  T.eq(rec.b.tool_fail, 0, 'exit code 0 (the echo after ls) is a success')
  write(transcript, assistant_line("I'll run `date`, create `notes.txt`, then list `missing_dir`.", { name = 'Shell', input = { command = cmd1, description = 'Run date, write notes.txt, list missing_dir' } })
    .. assistant_line('**date:** done') .. turn_ended('success'), 'a')
  T.wait(3000, function() return rec.state == 'done' end, 'turn end from the transcript')
  T.eq(rec.b.turns, 1, 'one turn')

  -- turn 2: the CLI rewrites the whole file, without turn 1's turn_ended
  write(proj .. '/notes.txt', 'one\ntwo\nthree\n')
  local before = user_line(prompt1) .. assistant_line("I'll run `date`, create `notes.txt`, then list `missing_dir`.", { name = 'Shell', input = { command = cmd1, description = 'Run date, write notes.txt, list missing_dir' } })
    .. assistant_line('**date:** done')
  write(transcript, before .. user_line('Using your file edit tool (not shell), change two to TWO in notes.txt and add a new file b.txt with: hi. Then run exactly: ls missing_dir'))
  T.wait(3000, function() return rec.b.prompts == 2 end, 'prompt after a rewrite')
  T.eq(rec.b.turns, 1, 'turn 1 not ended twice')
  local id1, id2 = 'call-d8f195b3-28a6-47a7-a7fe-326a6ad87b3e-1\nfc_ba8c3f10-7385-9833-8d92-32ab8ff9215b_0', 'call-d8f195b3-28a6-47a7-a7fe-326a6ad87b3e-2\nfc_ba8c3f10-7385-9833-8d92-32ab8ff9215b_1'
  local notes, b = proj .. '/notes.txt', proj .. '/b.txt'
  -- reads first (the ids come back for the writes), b.txt isn't there yet
  hook('preToolUse', sid, P('preToolUse', { tool_name = 'Read', tool_input = { file_path = notes }, tool_use_id = id1 }))
  hook('preToolUse', sid, P('preToolUse', { tool_name = 'Read', tool_input = { file_path = b }, tool_use_id = id2 }))
  hook('postToolUse', sid, P('postToolUse', { tool_name = 'Read', tool_input = { file_path = notes }, duration = 12.5, tool_use_id = id1,
    tool_output = vim.json.encode({ file_path = notes, content_length = 14 }) }))
  hook('postToolUseFailure', sid, P('postToolUseFailure', { tool_name = 'Read', tool_input = { file_path = b }, duration = 1.128, tool_use_id = id2,
    error_message = 'File not found: ' .. b, failure_type = 'error', is_interrupt = false }))
  T.wait(3000, function() return rec.b.tool_fail == 1 end, 'failed read')
  T.eq(rec.last.error, 'File not found: ' .. b, 'its error')
  -- the failing command (allowlisted: no question), and both writes, interleaved
  local shell2 = { command = 'ls missing_dir', timeout = 30000, cwd = '' }
  hook('preToolUse', sid, P('preToolUse', { tool_name = 'Shell', tool_input = shell2, cwd = '', tool_use_id = 'bfb43058-f0ad-4740-8c73-a0c0ff3d1489' }))
  hook('preToolUse', sid, P('preToolUse', { tool_name = 'Write', tool_input = { content = 'one\nTWO\nthree\n', file_path = notes }, tool_use_id = id1 }))
  hook('preToolUse', sid, P('preToolUse', { tool_name = 'Write', tool_input = { content = 'hi\n', file_path = b }, tool_use_id = id2 }))
  T.wait(3000, function() return #vim.tbl_filter(function(e) return e.kind == 'PreToolUse' and e.raw.tool_use_id == id2 and e.raw.tool_name == 'Write' end, seen) == 1 end, 'pre writes')
  write(notes, 'one\nTWO\nthree\n'); write(b, 'hi\n')
  hook('afterFileEdit', sid, P('afterFileEdit', { file_path = notes, edits = { { old_string = 'two', new_string = 'TWO' } } }))
  hook('afterFileEdit', sid, P('afterFileEdit', { file_path = b, edits = { { old_string = '', new_string = 'hi\n' } } }))
  hook('postToolUseFailure', sid, P('postToolUseFailure', { tool_name = 'Shell', tool_input = shell2, cwd = '', duration = 92.857, tool_use_id = 'bfb43058-f0ad-4740-8c73-a0c0ff3d1489',
    error_message = 'ls: missing_dir: No such file or directory', failure_type = 'error', is_interrupt = false }))
  hook('postToolUse', sid, P('postToolUse', { tool_name = 'Write', tool_input = { content = 'one\nTWO\nthree\n', file_path = notes }, duration = 22.373, tool_use_id = id1,
    tool_output = vim.json.encode({ file_path = notes, success = true }) }))
  hook('postToolUse', sid, P('postToolUse', { tool_name = 'Write', tool_input = { content = 'hi\n', file_path = b }, duration = 16.571, tool_use_id = id2,
    tool_output = vim.json.encode({ file_path = b, success = true }) }))
  T.wait(3000, function() return rec.b.by_tool.Write and rec.b.by_tool.Edit end, 'existing file -> Edit, new one -> Write')
  T.eq(rec.b.added, 2, 'added'); T.eq(rec.b.removed, 1, 'removed'); T.eq(rec.b.files, 2, 'files touched')
  T.eq(rec.b.by_tool.Bash.fail, 1, 'the failing command'); T.eq(rec.b.tool_fail, 2, 'failed tools')
  assert(not vim.tbl_filter(function(e) return e.kind == 'PreToolUse' and e.raw.tool_name == 'Bash' end, seen)[1].raw.tool_input.content, 'no file contents passed on')
  write(transcript, assistant_line('Updated `notes.txt`.') .. turn_ended('success'), 'a')
  T.wait(3000, function() return rec.b.turns == 2 end, 'turn 2 ended')
  T.eq(rec.state, 'done', 'done')
  T.eq(rec.b.perm_asks, 1, 'no more questions')

  -- Ctrl-C twice: sessionEnd
  hook('sessionEnd', sid, P('sessionEnd', { reason = 'completed', final_status = 'completed', duration_ms = 79720, is_background_agent = false }))
  T.wait(3000, function() return cursor._watch[sid] == nil and rec.state == 'idle' end, 'sessionEnd: transcript no longer watched, the process is still there')
  -- privacy: the payloads' email never reaches the bus
  for _, e in ipairs(seen) do
    assert(not vim.inspect({ e.raw, e.d }):find('someone@example.com', 1, true), e.kind .. ' leaked the email')
  end
  events.off('*', fn)
  gone(sid)
end)

T.test('cursor: grep and MCP calls are named like Claude (from the CLI code)', function()
  local sid = require('up.sessions').uuid()
  local proj = tmp .. '/proj'
  local rec = stats.session(sid)
  local seen = {}
  local fn = events.on('PreToolUse', function(e) if e.sid == sid then seen[#seen + 1] = e.raw end end)
  hook('preToolUse', sid, payload('preToolUse', sid, { tool_name = 'Grep', tool_input = { pattern = 'TODO', file_path = proj }, tool_use_id = 't5' }))
  T.wait(3000, function() return #seen == 1 end, 'grep')
  hook('preToolUse', sid, payload('preToolUse', sid, { tool_name = 'MCP:search', tool_input = { q = 'x' }, tool_use_id = 't6', mcp_server_name = 'docs' }))
  T.wait(3000, function() return rec.tool and rec.tool.name == 'mcp__docs__search' end, 'MCP tool named like Claude')
  T.eq(seen[1].tool_input.path, proj, 'Grep takes `path`')
  events.off('PreToolUse', fn)
end)

T.test('cursor: an error turn with no prompt; a resumed chat rewritten from the top', function()
  local sid = require('up.sessions').uuid()
  local proj = tmp .. '/proj'
  local rec = stats.session(sid)
  local path = cursor.store.transcript(sid, proj)
  live_session(sid, proj)
  cursor.watch({ id = sid, cwd = proj })
  -- a model the plan doesn't include: no user line, only this
  write(path, turn_ended('error', FREE))
  T.wait(3000, function() return rec.state == 'error' end, 'error -> StopFailure')
  T.eq(rec.b.prompts, 0, 'no prompt seen'); T.eq(rec.b.stop_failures, 1, 'one failure')
  gone(sid)

  -- --resume: old turns aren't replayed; the first prompt rewrites the file,
  -- longer than before, and the old turn_ended is gone
  rec = stats.session(sid)
  rec.state = 'idle'
  live_session(sid, proj)
  cursor.watch({ id = sid, cwd = proj })
  T.sleep(200)
  T.eq(rec.b.stop_failures, 1, 'old error not reported again')
  write(path, user_line('Run date, then create notes.txt with lines one two three, then run: ls missing_dir'))
  T.wait(3000, function() return rec.b.prompts == 1 end, 'prompt after the rewrite')
  -- a line split across two writes
  write(path, '{"role":"assi', 'a')
  T.sleep(150)
  write(path, 'stant","message":{"content":[]}}\n' .. turn_ended('success'), 'a')
  T.wait(3000, function() return rec.state == 'done' end, 'turn end')
  T.eq(rec.b.prompts, 1, 'prompt counted once')
  require('up.sessions').by_id[sid].exited = true
  T.wait(3000, function() return cursor._watch[sid] == nil end, 'stopped when the session exited')
  gone(sid)
end)

T.test('cursor: hooks that report turns themselves win over the transcript', function()
  local sid = require('up.sessions').uuid()
  local proj = tmp .. '/proj'
  local rec = stats.session(sid)
  live_session(sid, proj)
  cursor.watch({ id = sid, cwd = proj })
  -- not sent to plugin hooks by 2026.12.15; ready for when they are
  hook('beforeSubmitPrompt', sid, payload('beforeSubmitPrompt', sid, { prompt = 'hi', attachments = {} }))
  T.wait(3000, function() return rec.b.prompts == 1 end, 'prompt from the hook')
  write(cursor.store.transcript(sid, proj), user_line('hi'), 'a')
  T.sleep(300)
  T.eq(rec.b.prompts, 1, 'not counted twice')
  hook('stop', sid, payload('stop', sid, { status = 'completed', loop_count = 0, input_tokens = 1200, output_tokens = 300 }))
  T.wait(3000, function() return rec.state == 'done' end, 'stop hook')
  T.eq(rec.b.tok_in, 1200, 'input tokens'); T.eq(rec.b.tok_out, 300, 'output tokens')
  hook('stop', sid, payload('stop', sid, { status = 'aborted', loop_count = 0 }))
  T.wait(3000, function() return rec.b.interrupts == 1 end, 'aborted -> Interrupt')
  gone(sid)
end)

T.test('cursor: a hook naming another transcript moves the watch, without replaying it', function()
  local sid = require('up.sessions').uuid()
  local proj = tmp .. '/proj'
  local rec = stats.session(sid)
  live_session(sid, proj)
  cursor.watch({ id = sid, cwd = proj })
  local other = tmp .. '/elsewhere/' .. sid .. '.jsonl'
  write(other, user_line('first'))
  write(cursor.store.transcript(sid, proj), user_line('first'))
  T.wait(3000, function() return rec.b.prompts == 1 end, 'prompt at the guessed path')
  hook('preToolUse', sid, payload('preToolUse', sid, { tool_name = 'Read', tool_input = { file_path = proj .. '/a' }, tool_use_id = 'r1', transcript_path = other }))
  T.wait(3000, function() return cursor._watch[sid] and cursor._watch[sid].path == other end, 'watch moved')
  T.sleep(200)
  T.eq(rec.b.prompts, 1, 'what was reported is not reported again')
  write(other, turn_ended('success'), 'a')
  T.wait(3000, function() return rec.state == 'done' end, 'the new file is followed')
  gone(sid)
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
  -- one we launched (our plugin dir in its args), named cursor-agent like the real one
  local bin = tmp .. '/bin/cursor-agent'
  vim.fn.mkdir(tmp .. '/bin', 'p')
  uv.fs_symlink(vim.v.progpath, bin)
  local job = vim.fn.jobstart({ bin, '--headless', '--clean', '-c', 'sleep 5 | qa!', '--', '--resume', A, '--plugin-dir', cursor.PLUGIN })
  T.wait(3000, function() return st.in_use(A) end, 'a cursor-agent with our plugin dir runs it')
  T.eq(st.in_use(B), false, 'not another chat')
  vim.fn.jobstop(job)
  local r = require('up.resume').list({ agent = 'cursor' })
  T.eq(#r, 2, 'resume picker sees them'); T.eq(r[1].agent, 'cursor', 'tagged')
  T.eq(st.slug('/Users/me/my_app.v2/'), 'Users-me-my-app-v2', 'project slug')
end)

-- a session whose terminal shows these lines at the top and nothing below,
-- as Cursor draws early in a chat
local function on_screen(sid, lines)
  local s = require('up.sessions').by_id[sid]
  s.buf = s.buf or vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(s.buf, 0, -1, false, vim.list_extend(vim.deepcopy(lines), vim.fn['repeat']({ '' }, 45)))
end

T.test('cursor: an approval near the top of a tall, still empty terminal is seen', function()
  local sid = require('up.sessions').uuid()
  local proj = tmp .. '/proj'
  local rec = stats.session(sid)
  live_session(sid, proj)
  cursor.watch({ id = sid, cwd = proj })
  hook('preToolUse', sid, payload('preToolUse', sid, { tool_name = 'Shell', tool_input = { command = 'cat a.txt' }, tool_use_id = 's1' }))
  T.wait(3000, function() return rec.state == 'busy' end, 'busy')
  on_screen(sid, { '  $ cat a.txt', ' Run this command?', ' Not in allowlist: cat', '  → Run (once) (y)' })
  T.wait(3000, function() return rec.state == 'waiting' end, 'NEEDS YOU')
  T.eq(rec.waiting_for, 'Bash', 'what it waits for')
  on_screen(sid, { '  $ cat a.txt', '  → Tell the agent what to do instead (Enter to send, empty to skip, Esc to cancel)' })
  T.sleep(1400)
  T.eq(rec.state, 'waiting', 'said no: it still waits for what to do instead')
  on_screen(sid, { '  $ cat a.txt 3s' }) -- approved, and still running
  T.wait(3000, function() return rec.state == 'busy' end, 'working again before the command ends')
  T.eq(rec.b.perm_asks, 1, 'one question')
  gone(sid)
end)

T.test('cursor: /new-chat is followed to its own transcript, and only that one', function()
  local sid, new = require('up.sessions').uuid(), require('up.sessions').uuid()
  local proj = tmp .. '/newchat'
  vim.fn.mkdir(proj, 'p')
  local rec = stats.session(sid)
  live_session(sid, proj)
  local old = cursor.store.transcript(sid, proj)
  cursor.watch({ id = sid, cwd = proj })
  on_screen(sid, { '  → Plan, search, build anything' })
  T.sleep(700)
  on_screen(sid, { ' hello', '  → Add a follow-up' })
  write(old, user_line('hello') .. turn_ended('success'))
  T.wait(3000, function() return rec.state == 'done' end, 'first chat')
  -- a Cursor the user runs elsewhere in this folder: not ours, never read
  write(cursor.store.transcript(require('up.sessions').uuid(), proj), user_line('private'))
  T.sleep(1200)
  T.eq(cursor._watch[sid].path, old, 'still on our own chat')
  T.eq(rec.b.prompts, 1, 'the other chat is not counted')
  on_screen(sid, { '  → Plan, search, build anything' }) -- /new-chat
  T.sleep(1200)
  on_screen(sid, { ' again', '  → Add a follow-up' })
  write(cursor.store.transcript(new, proj), user_line('again'))
  T.wait(3000, function() return rec.b.prompts == 2 end, 'the new chat')
  T.eq(cursor._watch[sid].path, cursor.store.transcript(new, proj), 'watching the new transcript')
  T.eq(require('up.sessions').by_id[sid].native, new, 'the card remembers it for later')
  -- the first hooks after it still name the old chat; a subagent names its own
  local function read(id, path) hook('preToolUse', sid, payload('preToolUse', id, { tool_name = 'Read', tool_input = { file_path = proj .. '/a' }, tool_use_id = 'n' .. id, transcript_path = path })) end
  read(sid, old)
  read('sub', vim.fs.dirname(cursor.store.transcript(new, proj)) .. '/subagents/sub.jsonl')
  T.sleep(300)
  T.eq(cursor._watch[sid].path, cursor.store.transcript(new, proj), 'stays on the new chat')
  gone(sid)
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
