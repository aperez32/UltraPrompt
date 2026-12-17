-- The Codex CLI adapter, with no real `codex` run: its launch arguments,
-- recorded hook payloads (from a codex 0.178 session against a scripted fake
-- model) posted through the real hook shim, and the session store on fixture
-- rollouts. Run: UP_TEST_APP=ultraprompt-test-codex poc/tests/run agent_codex
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h') .. '/lib.lua')
local uv = vim.uv
local root = require('up').root
local codex = require('up.agents.codex')
local tel = require('up.telemetry')
local stats = require('up.stats')
local server = require('up.server')
local FIX = root .. '/agents/codex/fixtures'
local CODEX_ID = '01a285eb-ac87-7cc0-9546-03390fbd9d0f'

local function read(path)
  local f = assert(io.open(path, 'r'))
  local s = f:read('*a')
  f:close()
  return s
end

local function write(path, text)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ':h'), 'p')
  local f = assert(io.open(path, 'w'))
  f:write(text)
  f:close()
end

-- A throwaway CODEX_HOME holding the recorded rollout (paths pointed at it).
local tmp = vim.fn.tempname()
local home, proj = tmp .. '/codex-home', tmp .. '/proj'
vim.fn.mkdir(proj, 'p')
vim.env.CODEX_HOME = home
local function rollout_path(id, day) return string.format('%s/sessions/2026/12/%s/rollout-2026-12-%sT16-32-24-%s.jsonl', home, day, day, id) end
local ROLLOUT = rollout_path(CODEX_ID, '17')
write(ROLLOUT, (read(FIX .. '/rollout.jsonl'):gsub('/tmp/up%-codex%-proj', proj)))
-- start clean: no pairings left over from an earlier run
os.remove(vim.fn.stdpath('state') .. '/codex-sessions.json')

T.run(function()

T.test('codex: registered as a built-in agent', function()
  local a = require('up.agents').get('codex')
  assert(a, 'up.agents knows codex')
  T.eq(a.label, 'Codex', 'label')
  T.eq(a.bin, 'codex', 'bin')
  assert(a.store and a.normalize, 'has a store and a normalize')
end)

T.test('codex: command() adds per-session hooks and their trust, nothing else', function()
  local argv = codex.command({ id = 'ours-cmd', cwd = proj })
  T.eq(argv[1], 'codex', 'binary')
  T.eq(argv[2], '-c', 'no subcommand for a new session')
  local hooks, state = {}, nil
  for i, a in ipairs(argv) do
    if argv[i - 1] == '-c' then
      local ev = a:match('^hooks%.(%u%a+)=')
      if ev then hooks[ev] = a end
      if a:find('^hooks%.state=') then state = a end
    end
    assert(not a:find('dangerously', 1, true), 'never bypasses trust for everything')
  end
  T.eq(vim.tbl_count(hooks), vim.tbl_count(codex.EVENTS), 'one hook per event')
  assert(hooks.PostToolUse:find('x-up-event: PostToolUse', 1, true), 'event name in the shim')
  assert(hooks.PostToolUse:find('$UP_URL/hook/codex', 1, true), 'shim posts to /hook/codex')
  assert(hooks.Interrupt:find('timeout=3', 1, true), 'within the 3s cap for Interrupt/SessionEnd')
  for ev, label in pairs(codex.EVENTS) do
    local h = codex.trust_hash(ev, tel.hook_shim('codex', ev))
    assert(state:find('"/<session-flags>/config.toml:' .. label .. ':0:0"={trusted_hash="' .. h .. '"}', 1, true), 'trust for ' .. ev)
  end
  -- Codex's own hash for this exact hook, as it wrote it after "Trust all"
  local recorded = 'curl -s --max-time 3 -H "x-up-token: $UP_TOKEN" -H "x-up-session: $UP_SESSION" -H "x-up-event: Interrupt" --data-binary @- "$UP_URL/hook/codex" >/dev/null 2>&1 || true'
  T.eq(codex.trust_hash('Interrupt', recorded), 'sha256:167a68d2e82b7996c520adace9983e681887929bf03d6e677a22b6209a9c9b8e', 'same hash recipe as Codex')
  local extra = codex.command({ id = 'x', cwd = proj }, { bin = '/opt/codex', args = { '-m', 'gpt-5.5' } })
  T.eq(extra[1], '/opt/codex', 'bin override')
  T.eq(extra[#extra], 'gpt-5.5', 'extra args last')
  T.eq(vim.tbl_count(codex.env({ id = 'x' })), 0, 'no extra env: hooks come from the shim env every session gets')
end)

T.test('codex: recorded hooks through the shim become stats (tools, diff, wait, done, interrupt)', function()
  stats.setup()
  tel.start()
  local ours = 'codex-ours-1'
  local env = { UP_URL = server.url(''), UP_TOKEN = server.token, UP_SESSION = ours }
  local function send(line)
    local x = vim.json.decode(line)
    local body = vim.json.encode(x.payload):gsub('%$ROLLOUT', ROLLOUT):gsub('%$CWD', proj)
    write(tmp .. '/payload.json', body)
    T.sh('cat ' .. vim.fn.shellescape(tmp .. '/payload.json') .. ' | ' .. tel.hook_shim('codex', x.event), env)
    return x.event
  end
  local lines = vim.split(vim.trim(read(FIX .. '/hooks.jsonl')), '\n')
  local s
  -- send the recorded hooks up to and including the next `event`
  local function upto(event)
    while #lines > 0 do
      if send(table.remove(lines, 1)) == event then return end
    end
  end
  upto('SessionStart')
  T.wait(2000, function() s = stats.sessions[ours]; return s end, 'session from the hook')
  T.eq(codex.store.codex_id(ours), CODEX_ID, 'SessionStart paired our id with Codex\'s')
  upto('UserPromptSubmit')
  T.wait(2000, function() return s.state == 'busy' end, 'busy after the prompt')
  upto('PermissionRequest')
  T.wait(2000, function() return s.state == 'waiting' end, 'waiting on the approval')
  T.eq(s.waiting_for, 'Bash', 'waiting for a shell command')
  upto('Stop')
  T.wait(2000, function() return s.state == 'done' end, 'done after Stop')
  local b = s.b
  T.eq(b.prompts, 1, 'prompts'); T.eq(b.tools, 5, 'tools'); T.eq(b.tool_fail, 1, 'the exit 3 failed')
  T.eq(b.bash, 3, 'shell calls are Bash'); T.eq(b.by_tool.Write.n, 1, 'new file -> Write'); T.eq(b.by_tool.Edit.n, 1, 'update -> Edit')
  T.eq(b.added, 5, 'lines added (3 new + 2)'); T.eq(b.removed, 1, 'lines removed'); T.eq(b.files, 1, 'one file touched')
  T.eq(b.perm_asks, 1, 'approval counted')
  T.eq(b.api, 1, 'model call'); T.eq(b.tok_in, 600, 'uncached input'); T.eq(b.tok_cache_read, 400, 'cached input'); T.eq(b.tok_out, 50, 'output')
  T.eq(s.last.name, 'Bash', 'last tool'); T.eq(s.last.ok, false, 'last tool failed')
  assert(tostring(s.last.error):find('exit 3', 1, true), 'exit code from the rollout: ' .. tostring(s.last.error))
  upto('PostCompact')
  T.wait(2000, function() return b.compactions == 1 end, 'compaction counted')
  T.sleep(100)
  T.eq(s.state, 'busy', 'a compaction mid-turn (SessionStart compact) keeps it busy')
  upto('PreToolUse')
  T.wait(2000, function() return s.tool and s.tool.summary == 'sleep 30' end, 'the slow command runs')
  upto('Interrupt')
  T.wait(2000, function() return s.state == 'idle' end, 'Esc -> idle')
  T.eq(b.interrupts, 1, 'interrupt counted')
  upto('SessionEnd')
  T.wait(2000, function() return s.state == 'exited' end, 'exited')
end)

T.test('codex: resume uses Codex\'s id for ours, or the id it is given', function()
  local argv = codex.command({ id = 'codex-ours-1', cwd = proj, resume = true })
  T.eq(argv[2], 'resume', 'resume subcommand'); T.eq(argv[3], CODEX_ID, 'paired id')
  argv = codex.command({ id = CODEX_ID, cwd = proj, resume = true })
  T.eq(argv[3], CODEX_ID, 'a Codex id from the picker as is')
end)

T.test('codex: store lists rollouts from CODEX_HOME (titles, cwd filter, no sub-agents or empty ones)', function()
  local fixture = read(ROLLOUT)
  local other, sub, empty = '01a285ff-0000-7000-8000-000000000002', '01a285ff-0000-7000-8000-000000000003', '01a285ff-0000-7000-8000-000000000004'
  write(rollout_path(other, '16'), (fixture:gsub(vim.pesc(CODEX_ID), other):gsub(vim.pesc(proj), '/elsewhere'):gsub('make a file please', 'other project')))
  write(rollout_path(sub, '17'), (fixture:gsub(vim.pesc(CODEX_ID), sub):gsub('"thread_source":"user"', '"thread_source":"subagent"')))
  write(rollout_path(empty, '17'), vim.split(fixture:gsub(vim.pesc(CODEX_ID), empty), '\n')[1] .. '\n')
  write(home .. '/session_index.jsonl', table.concat({
    vim.json.encode({ id = CODEX_ID, thread_name = 'first name', updated_at = 'x' }),
    vim.json.encode({ id = CODEX_ID, thread_name = 'Make a file', updated_at = 'y' }),
  }, '\n') .. '\n')
  uv.fs_utime(rollout_path(other, '16'), os.time() - 100, os.time() - 100)
  uv.fs_utime(ROLLOUT, os.time(), os.time())
  local list = codex.store.list()
  T.eq(#list, 2, 'two resumable sessions')
  T.eq(list[1].id, CODEX_ID, 'newest first')
  T.eq(list[1].cwd, proj, 'cwd from session_meta')
  T.eq(list[1].first, 'make a file please', 'first prompt, not the injected context')
  T.eq(list[1].title, 'Make a file', 'latest thread name')
  T.eq(list[2].first, 'other project', 'the other one')
  T.eq(#codex.store.list({ cwd = proj }), 1, 'cwd filter')
  T.eq(#codex.store.list({ limit = 1 }), 1, 'limit')
  T.eq(codex.store.find(CODEX_ID), ROLLOUT, 'find by Codex id')
  T.eq(codex.store.find('codex-ours-1'), ROLLOUT, 'find by our id')
  T.eq(codex.store.find(empty), nil, 'no prompt: nothing to resume')
  T.eq(codex.store.find('nope'), nil, 'unknown id')
  -- in use while some process holds its writer lock
  T.eq(codex.store.in_use(CODEX_ID), false, 'not in use')
  local lock = home .. '/thread-writer-locks/' .. CODEX_ID .. '.lock'
  write(lock, '')
  local holder = vim.system({ 'sh', '-c', 'exec 3<"$1"; sleep 10', 'sh', lock })
  T.sleep(200)
  T.eq(codex.store.in_use('codex-ours-1'), true, 'lock held -> in use')
  holder:kill(9)
end)

-- A real session (codex 0.178, gpt-6-luna, `-s read-only`, ChatGPT login):
-- echo + a sandbox-refused write; an approved apply_patch (Add) + `ls` of a
-- missing file; quit, `codex resume`, an approved Update + a refused touch;
-- then Esc on an approval. The model works in code mode: its one `exec` tool
-- runs JS that calls exec_command / apply_patch, and the hooks report those
-- nested calls. The rollout is trimmed to what the adapter reads.
T.test('codex: a recorded real-model session (approvals, sandbox refusals, resume, Esc)', function()
  local LIVE_ID = '01a28615-ae99-7532-b1bf-0e82196842d5'
  local live = tmp .. '/live/rollout-2026-12-17T17-18-17-' .. LIVE_ID .. '.jsonl'
  write(live, (read(FIX .. '/live-rollout.jsonl'):gsub('/tmp/up%-codex%-proj', proj)))
  local info = codex.store.read(live, {})
  T.eq(info.id, LIVE_ID, 'id from session_meta'); T.eq(info.cwd, proj, 'cwd')
  T.eq(info.first, 'Run the shell command: echo hi. Then create notes.txt containing the line one.', 'first typed prompt')
  T.eq(info.sub, false, 'a user thread')
  local item = codex.exec_result(live, 'exec-bc43abff-6242-4ce2-aad1-d673b0ac3a09')
  T.eq(item and item.exit_code, 1, 'ls exit code'); T.eq(item.status, 'failed', 'ls status')
  T.eq(codex.exec_result(live, 'exec-30a7bc84-126e-457e-8e2c-d44a267154ca'), nil, 'a refused command has no finished item')

  stats.setup()
  tel.start()
  local ours = 'codex-live-1'
  local env = { UP_URL = server.url(''), UP_TOKEN = server.token, UP_SESSION = ours }
  local lines = vim.split(vim.trim(read(FIX .. '/live-hooks.jsonl')), '\n')
  local function upto(event, n)
    n = n or 1
    while #lines > 0 do
      local x = vim.json.decode(table.remove(lines, 1))
      local body = vim.json.encode(x.payload):gsub('%$ROLLOUT', live):gsub('%$CWD', proj)
      write(tmp .. '/payload.json', body)
      T.sh('cat ' .. vim.fn.shellescape(tmp .. '/payload.json') .. ' | ' .. tel.hook_shim('codex', x.event), env)
      if x.event == event then
        n = n - 1
        if n == 0 then return end
      end
    end
  end
  local s
  upto('SessionStart')
  T.wait(2000, function() s = stats.sessions[ours]; return s end, 'session from the hook')
  T.eq(codex.store.codex_id(ours), LIVE_ID, 'paired with Codex\'s id')
  upto('Stop')
  T.wait(2000, function() return s.state == 'done' end, 'turn 1 done')
  local b = s.b
  T.eq(b.tools, 2, 'echo + printf'); T.eq(b.tool_fail, 1, 'the sandbox refused the write')
  T.eq(s.last.name, 'Bash', 'last tool'); T.eq(s.last.ok, false, 'refused -> failed')
  assert(tostring(s.last.error):find('Operation not permitted', 1, true), 'refusal text: ' .. tostring(s.last.error))
  upto('PermissionRequest')
  T.wait(2000, function() return s.state == 'waiting' end, 'waiting on the approval')
  T.eq(s.waiting_for, 'Write', 'a new file (apply_patch Add)')
  upto('Stop')
  T.wait(2000, function() return s.state == 'done' end, 'turn 2 done')
  T.eq(b.by_tool.Write.n, 1, 'Write'); T.eq(b.tool_fail, 2, 'ls failed')
  assert(tostring(s.last.error):find('exit 1', 1, true), 'exit code from the rollout: ' .. tostring(s.last.error))
  upto('SessionEnd')
  T.wait(2000, function() return s.state == 'exited' end, 'quit')
  upto('SessionStart')
  T.wait(2000, function() return s.state == 'idle' end, 'resumed')
  T.eq(codex.store.codex_id(ours), LIVE_ID, 'resume keeps Codex\'s id')
  upto('PermissionRequest')
  T.wait(2000, function() return s.state == 'waiting' and s.waiting_for == 'Edit' end, 'waiting on an Update -> Edit')
  upto('Stop')
  T.wait(2000, function() return s.state == 'done' end, 'turn 3 done')
  T.eq(b.by_tool.Edit.n, 1, 'Edit'); T.eq(b.tool_fail, 3, 'refused touch failed')
  upto('PermissionRequest')
  T.wait(2000, function() return s.state == 'waiting' end, 'waiting again')
  upto('Interrupt')
  T.wait(2000, function() return s.state == 'idle' end, 'Esc on the approval interrupts the turn')
  T.wait(2000, function() return b.api == 10 end, 'every model call')
  T.eq(b.prompts, 4, 'prompts'); T.eq(b.tools, 6, 'tools'); T.eq(b.bash, 4, 'shell calls')
  T.eq(b.added, 2, 'lines added'); T.eq(b.removed, 0, 'lines removed'); T.eq(b.files, 1, 'one file')
  T.eq(b.perm_asks, 3, 'approvals'); T.eq(b.interrupts, 1, 'interrupt')
  T.eq(b.tok_in, 13311, 'uncached input'); T.eq(b.tok_cache_read, 114972, 'cached input'); T.eq(b.tok_out, 619, 'output')
  T.eq(b.cost, 0, 'no cost: Codex reports none')
end)

T.test('codex: apply_patch -> files and +/- hunks; shell exit codes from the rollout', function()
  local files, hunks, created = codex.parse_patch(table.concat({
    '*** Begin Patch', '*** Update File: a.lua', '@@', ' x', '-y', '+z', '*** Add File: b.lua', '+1', '+2',
    '*** Delete File: c.lua', '*** End Patch', '',
  }, '\n'))
  T.eq(#files, 3, 'three files'); T.eq(files[1].path, 'a.lua', 'first file'); T.eq(created, false, 'not only new files')
  local n = 0
  for _, h in ipairs(hunks) do n = n + #h.lines end
  T.eq(n, 4, 'changed lines only')
  local item = codex.exec_result(ROLLOUT, 'call_1')
  T.eq(item and item.exit_code, 3, 'exit code'); T.eq(item.status, 'failed', 'status')
  T.eq(codex.exec_result(ROLLOUT, 'call_404'), nil, 'unknown call')
  local out = codex.normalize({ hook_event_name = 'PostToolUse', tool_name = 'apply_patch', cwd = '/p',
    tool_input = { command = '*** Begin Patch\n*** Update File: x\n@@\n-a\n*** End Patch' }, tool_response = 'Exit code: 1\nOutput:\nfailed' }, { headers = {} })
  T.eq(out[1].kind, 'PostToolUseFailure', 'a failed patch')
  T.eq(out[1].raw.tool_input.file_path, '/p/x', 'path made absolute')
  T.eq(#codex.normalize({ hook_event_name = 'Nope' }, { headers = {} }), 0, 'unknown events dropped')
end)

end)
