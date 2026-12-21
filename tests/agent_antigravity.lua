-- The Antigravity CLI (agy) adapter, without agy: launch command, hook file,
-- recorded hook / status-line payloads posted the way agy posts them, and the
-- conversation store on a fixture database.
-- Fixtures were recorded from agy 1.5.32 (gemini-4-hydrogen-low) run through
-- ULTRAPROMPT, paths and email scrubbed. Derived from recorded ones, for events
-- the probe didn't produce: stop_canceled, stop_error, sub_*, pre_ask_question.
-- Run: UP_TEST_APP=ultraprompt-test-antigravity tests/run agent_antigravity
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h') .. '/lib.lua')
local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, 'p')
-- agy's data dir for the whole suite: never the real ~/.gemini
vim.env.UP_ANTIGRAVITY_HOME = tmp .. '/agy-home'
vim.fn.mkdir(vim.env.UP_ANTIGRAVITY_HOME, 'p')

local agents = require('up.agents')
local telemetry = require('up.telemetry')
local stats = require('up.stats')
local server = require('up.server')
local A = agents.get('antigravity')
stats.persist = false
-- the id map from an earlier run of this suite (same state dir) would leak in
os.remove(A.dir() .. '/ids.json')

local FIX = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h') .. '/agents/antigravity/fixtures'
local function fixture(name)
  local f = assert(io.open(FIX .. '/' .. name .. '.json', 'r'))
  local s = f:read('*a')
  f:close()
  return s
end

local function index(list, v)
  for i, x in ipairs(list) do if x == v then return i end end
  return nil
end

-- Run a command the way agy runs a hook / status line: `sh -c`, the payload on
-- stdin, in the environment our sessions get.
local function run_as_agy(cmd, payload, sid)
  local env = vim.tbl_extend('force', telemetry.env(), { UP_SESSION = sid, PATH = vim.env.PATH, HOME = vim.env.HOME })
  local f = assert(io.open(tmp .. '/payload.json', 'w'))
  f:write(payload)
  f:close()
  return T.sh('{ ' .. cmd .. '\n} < ' .. vim.fn.shellescape(tmp .. '/payload.json'), env)
end

local function hook(name, sid) return run_as_agy(A.hook_command(), fixture(name), sid) end
local function status(name, sid)
  local cmd = vim.json.decode(A.settings()).statusLine.command
  return run_as_agy(cmd, fixture(name), sid)
end

T.run(function()

T.test('antigravity: registered as a built-in agent', function()
  assert(A, 'adapter loaded')
  T.eq(A.label, 'Antigravity', 'label')
  T.eq(A.bin, 'agy', 'bin')
  assert(A.store and A.normalize, 'store and normalize')
end)

T.test('antigravity: command adds our hook folder and a per-session status line', function()
  local cmd = A.command({ id = 'up-1', cwd = tmp }, { args = { '--model', 'flash' } })
  T.eq(cmd[1], 'agy', 'bin')
  local i = assert(index(cmd, '--add-dir'), '--add-dir')
  T.eq(cmd[i + 1], A.hook_dir(), 'hook folder')
  assert(not A.hook_dir():find(vim.fn.getcwd(), 1, true), 'hook folder outside the repo')
  local j = assert(index(cmd, '--settings'), '--settings')
  local settings = vim.json.decode(cmd[j + 1])
  T.eq(vim.tbl_keys(settings)[1], 'statusLine', 'only statusLine (agy rejects unknown keys)')
  assert(settings.statusLine.command:find('/hook/antigravity', 1, true), 'status posts to us')
  assert(settings.statusLine.command:find('x-up-event: StatusLine', 1, true), 'tagged StatusLine')
  T.eq(settings.statusLine.stack_with_default, true, 'built-in status line kept')
  assert(not index(cmd, '--conversation'), 'new session: no --conversation')
  T.eq(cmd[#cmd], 'flash', 'extra args last')
  -- the hook file: agy's format, every event, the shared shim answering {}
  local f = assert(io.open(A.hook_dir() .. '/.agents/hooks.json'))
  local h = vim.json.decode(f:read('*a')).ultraprompt
  f:close()
  for _, ev in ipairs(A.EVENTS) do assert(h[ev], 'hook for ' .. ev) end
  T.eq(h.PreToolUse[1].matcher, '*', 'all tools')
  T.eq(h.PreToolUse[1].hooks[1].command, telemetry.hook_shim('antigravity') .. "; echo '{}'", 'tool hook command')
  T.eq(h.Stop[1].command, A.hook_command(), 'non-tool events list handlers directly')
  T.eq(vim.tbl_count(A.env({ id = 'up-1' })), 0, 'no extra env: telemetry.env() covers it')
end)

T.test('antigravity: resume passes agy its own conversation id', function()
  A.remember('up-resume', 'conv-resume')
  local cmd = A.command({ id = 'up-resume', cwd = tmp, resume = true })
  T.eq(cmd[index(cmd, '--conversation') + 1], 'conv-resume', 'mapped id')
  cmd = A.command({ id = 'picked-from-agy', cwd = tmp, resume = true })
  T.eq(cmd[index(cmd, '--conversation') + 1], 'picked-from-agy', 'agy id as is')
end)

T.test("antigravity: the user's own status line keeps running", function()
  local p = vim.env.UP_ANTIGRAVITY_HOME .. '/settings.json'
  local f = assert(io.open(p, 'w'))
  f:write(vim.json.encode({ statusLine = { type = 'command', command = 'echo MINE', padding = 1 } }))
  f:close()
  local line = vim.json.decode(A.settings()).statusLine
  T.eq(line.padding, 1, 'their options kept')
  local r = run_as_agy(line.command, fixture('status_idle'), 'up-mine')
  T.eq(vim.trim(r.stdout), 'MINE', 'their output shown')
  os.remove(p)
end)

T.test('antigravity: the status line alone drives a session when no hook arrives', function()
  stats.setup()
  A.hooks_seen = false
  local sid = 'agy-status-only'
  -- agy starting up: no conversation yet, nothing happens
  status('status_starting', sid)
  local rec
  T.wait(5000, function() rec = stats.sessions[sid]; return rec ~= nil end, 'status seen')
  T.eq(rec.b.prompts, 0, 'no turn while starting')
  T.eq(A.conversation_of(sid), nil, 'no conversation id yet')
  status('status_working', sid)
  T.wait(5000, function() return rec.state == 'busy' end, 'busy')
  T.eq(rec.b.prompts, 1, 'a turn started')
  T.eq(rec.ctx, 3.0083984375, 'context window')
  T.eq(rec.model, 'Gemini 4 Hydrogen (Low)', 'model')
  status('status_confirm', sid)
  T.wait(5000, function() return rec.state == 'waiting' end, 'waiting on a confirmation')
  T.eq(rec.b.perm_asks, 1, 'permission ask counted')
  status('status_idle', sid)
  T.wait(5000, function() return rec.state == 'done' end, 'done')
  T.eq(rec.b.turns, 1, 'turn counted')
  T.eq(A.conversation_of(sid), '4f5fcbe9-7f49-44d8-aacd-066218b0f418', 'conversation id learned')
end)

T.test('antigravity: hook payloads become prompts, tools, diffs, failures and turns', function()
  -- two real turns, in the order agy sent them
  stats.setup()
  local sid = 'agy-hooks'
  hook('session_start', sid)
  hook('pre_invocation', sid)
  local rec
  T.wait(5000, function() rec = stats.sessions[sid]; return rec and rec.b.prompts == 1 end, 'prompt')
  T.eq(rec.state, 'busy', 'busy')
  T.eq(rec.model, 'gemini-4-hydrogen-low', 'model from SessionStart')
  hook('pre_run_command', sid)
  T.wait(5000, function() return rec.tool and rec.tool.name == 'Bash' end, 'running a command')
  T.eq(rec.tool.summary, 'ls -la', 'its command')
  hook('post_run_command', sid)
  hook('pre_write_file', sid)
  hook('post_write_file', sid)
  hook('pre_invocation_next', sid) -- the next model call in the same turn
  hook('stop', sid)
  T.wait(5000, function() return rec.state == 'done' end, 'first turn done')
  T.eq(rec.b.prompts, 1, 'one prompt for many model calls')
  T.eq(rec.b.added, 2, 'new file: its lines added')
  -- turn 2: an edit, then a command that fails
  hook('pre_invocation', sid)
  T.wait(5000, function() return rec.state == 'busy' end, 'second turn')
  hook('pre_edit_file', sid)
  hook('post_edit_file', sid)
  hook('pre_run_command_failed', sid)
  hook('post_run_command_failed', sid)
  hook('pre_invocation_next', sid)
  hook('stop', sid)
  T.wait(5000, function() return rec.b.turns == 2 end, 'second turn done')
  T.eq(rec.state, 'done', 'done')
  T.eq(rec.b.prompts, 2, 'prompts')
  T.eq(rec.b.tools, 4, 'tools')
  T.eq(rec.b.bash, 2, 'shell commands')
  T.eq(rec.b.tool_fail, 1, 'failed command (exit 1)')
  T.eq(rec.b.by_tool.Bash.fail, 1, 'the failure is the Bash one')
  T.eq(rec.b.tests, 0, 'no test runs')
  T.eq(rec.b.files, 1, 'one file touched (written, then edited)')
  T.eq(rec.b.added, 2 + 1, 'lines added (new file + edit)')
  T.eq(rec.b.removed, 1, 'lines removed')
  T.eq(rec.b.by_tool.Edit.n, 1, 'edit_file -> Edit')
  T.eq(rec.b.by_tool.Write.n, 1, 'write_file -> Write')
  T.eq(A.conversation_of(sid), '4f5fcbe9-7f49-44d8-aacd-066218b0f418', 'conversation id learned')
  T.eq(A.store.find(sid), nil, 'nothing on disk for it')
end)

T.test('antigravity: waiting on you, interrupts, errors, subagents', function()
  stats.setup()
  local sid = 'agy-hooks-2'
  hook('pre_invocation', sid)
  hook('pre_run_command', sid)
  status('status_confirm', sid)
  local rec
  T.wait(5000, function() rec = stats.sessions[sid]; return rec and rec.state == 'waiting' end, 'waiting')
  T.eq(rec.waiting_for, 'Bash', 'waiting on the command')
  status('status_working', sid)
  T.wait(5000, function() return rec.state == 'busy' end, 'approved: busy again while the command runs')
  hook('post_run_command', sid)
  -- a subagent's model calls and stop don't start or end our turn
  hook('sub_pre_invocation', sid)
  hook('sub_stop', sid)
  T.sleep(200)
  T.eq(rec.b.prompts, 1, 'subagent prompt not counted')
  T.eq(rec.state, 'busy', 'subagent stop is not our stop')
  hook('stop_canceled', sid)
  T.wait(5000, function() return rec.b.interrupts == 1 end, 'interrupt')
  T.eq(rec.state, 'idle', 'idle after Ctrl-C')
  -- the agent asks a question: it waits on you
  hook('pre_invocation', sid)
  hook('pre_ask_question', sid)
  T.wait(5000, function() return rec.state == 'waiting' end, 'question waits')
  hook('stop_error', sid)
  T.wait(5000, function() return rec.state == 'error' end, 'error')
  T.eq(rec.b.stop_failures, 1, 'failed turn')
  -- status lines no longer drive turns once hooks arrived
  status('status_idle', sid)
  T.sleep(200)
  T.eq(rec.state, 'error', 'status idle ignored')
end)

T.test('antigravity: stopped with Esc or Ctrl-C (no Stop hook, the status line just goes idle)', function()
  stats.setup()
  local sid = 'agy-stopped'
  hook('pre_invocation', sid)
  hook('pre_run_command', sid)
  status('status_confirm', sid)
  local rec
  T.wait(5000, function() rec = stats.sessions[sid]; return rec and rec.state == 'waiting' end, 'asking')
  status('status_idle', sid) -- denied
  T.wait(4000, function() return rec.state == 'idle' end, 'idle again')
  T.eq(rec.b.interrupts, 1, 'one interrupt')
  T.eq(vim.tbl_count(rec.pending), 0, 'nothing pending')
  -- stopped, and the next prompt comes at once
  hook('pre_invocation', sid)
  status('status_working', sid)
  status('status_idle', sid)
  hook('pre_invocation', sid)
  status('status_working', sid)
  T.wait(5000, function() return rec.b.prompts == 3 end, 'the next prompt counts')
  T.eq(rec.b.interrupts, 2, 'the stopped turn was closed')
  T.sleep(A.IDLE_GRACE + 300)
  T.eq(rec.state, 'busy', 'and the new one is left alone')
  -- a normal end: Stop, then idle
  hook('stop', sid)
  status('status_idle', sid)
  T.sleep(A.IDLE_GRACE + 300)
  T.eq(rec.state, 'done', 'done'); T.eq(rec.b.interrupts, 2, 'not an interrupt')
end)

T.test('antigravity: store lists, finds and reads conversations', function()
  if vim.fn.executable('sqlite3') ~= 1 then T.note('no sqlite3: skipped') return end
  local db = A.store.db()
  local cwd = tmp .. '/proj'
  local hookuri = 'file://' .. A.hook_dir()
  local sql = string.format([[
CREATE TABLE conversation_summaries (conversation_id text, title text NOT NULL DEFAULT "", preview text NOT NULL DEFAULT "",
  step_count integer NOT NULL DEFAULT 0, last_modified_time datetime NOT NULL, workspace_uris text NOT NULL,
  parent_conversation_id text NOT NULL DEFAULT "", nesting_depth integer NOT NULL DEFAULT 0, PRIMARY KEY (conversation_id));
INSERT INTO conversation_summaries VALUES
  ('aaaa-old', '', 'first   prompt here', 4, '2026-12-01 10:00:00.123456+00:00', '["file://%s","%s"]', '', 0),
  ('bbbb-new', 'Fix the cache', 'make it fast', 9, '2026-12-02 10:00:00+00:00', '["file://%s"]', '', 0),
  ('cccc-sub', 'a subagent', 'x', 3, '2026-12-03 10:00:00+00:00', '["file://%s"]', 'bbbb-new', 1),
  ('dddd-empty', '', '', 0, '2026-12-04 10:00:00+00:00', '["file://%s"]', '', 0),
  ('eeee-other', 'Elsewhere', 'y', 2, '2026-11-30 10:00:00+00:00', '["file:///some/other%%20dir"]', '', 0);
]], cwd, hookuri, cwd, cwd, cwd)
  local r = vim.system({ 'sqlite3', db, sql }, { text = true }):wait(5000)
  T.eq(r.code, 0, 'fixture db')
  local all = A.store.list()
  T.eq(#all, 3, 'subagents and empty conversations left out')
  T.eq(all[1].id, 'bbbb-new', 'newest first')
  T.eq(all[1].title, 'Fix the cache', 'title')
  T.eq(all[2].first, 'first prompt here', 'first prompt from the preview')
  T.eq(all[2].cwd, cwd, 'project folder (fractional seconds and offset parsed)')
  T.eq(all[3].cwd, '/some/other dir', 'file URI decoded')
  assert(all[1].mtime > all[2].mtime, 'mtime')
  T.eq(#A.store.list({ cwd = cwd }), 2, 'only this project')
  T.eq(#A.store.list({ limit = 1 }), 1, 'limit')
  T.eq(A.store.find('bbbb-new'), 'bbbb-new', 'by agy id')
  A.remember('up-session-7', 'aaaa-old')
  T.eq(A.store.find('up-session-7'), 'aaaa-old', 'by our id')
  T.eq(A.store.find('dddd-empty'), nil, 'empty conversation: nothing to resume')
  T.eq(A.store.read(A.store.find('bbbb-new')).cwd, cwd, 'read what find returns')
  T.eq(require('up.resume').find('up-session-7', 'antigravity'), 'aaaa-old', 'through up.resume')
end)

T.test("antigravity: in_use asks agy's own conversations list", function()
  local fake = tmp .. '/fake-agy'
  local f = assert(io.open(fake, 'w'))
  -- agy 1.5.32's layout
  f:write('#!/bin/sh\ncat <<EOF\nSaved conversations: 2 (total 3.2 MB)\n\n'
    .. 'ID                                    SIZE      MODIFIED          STATUS  TITLE\n'
    .. 'aaaa-old                              2.7 MB    2026-12-01 10:00  active  Run Shell Command And Create File\n'
    .. 'bbbb-new                              544.0 KB  2026-12-02 10:00  idle    Fix the cache\nEOF\n')
  f:close()
  vim.fn.setfperm(fake, 'rwxr-xr-x')
  local bin = A.bin
  A.bin = fake
  T.eq(A.store.in_use('aaaa-old'), true, 'active')
  T.eq(A.store.in_use('up-session-7'), true, 'active, by our id')
  T.eq(A.store.in_use('bbbb-new'), false, 'idle')
  A.bin = tmp .. '/no-such-agy'
  T.eq(A.store.in_use('aaaa-old'), false, 'no agy: not in use')
  A.bin = bin
end)

end)
