-- A fake coding agent, for demos and tests. No model, no tokens, no network
-- beyond 127.0.0.1. Runs on the Neovim ULTRAPROMPT already needs:
--
--   nvim -l tools/fake_agent.lua
--
-- It runs in a session terminal like the real agent, prints a transcript in
-- the same spirit, and reports the same telemetry a real Claude Code session
-- does to ULTRAPROMPT's local server: hooks (/hook), OpenTelemetry logs and
-- metrics (/v1/logs, /v1/metrics) and the status line (/status). So
-- everything behind it (event bus, stats, sidebar cards, alerts, dashboard)
-- runs for real.
--
-- Environment (set by ULTRAPROMPT for every session it starts):
--   UP_TOKEN, UP_SESSION, OTEL_EXPORTER_OTLP_ENDPOINT
--   UP_FAKE_NAME      label shown in the header
--   UP_FAKE_SCRIPT    scenarios for the first prompts, in order, comma
--                     separated (api, frontend, infra, ship, chaos, brain,
--                     quick, slow, finale); after that UP_FAKE_DEFAULT, or random
--   UP_FAKE_SPEND     dollars the "brain" scenario reports in one request
--   UP_FAKE_TOKENS    tokens the "brain" scenario reports
--   UP_FAKE_SPEED     time multiplier (0.1 = ten times faster)
--
-- The keyboard is read raw, with a small line editor: macOS caps a line typed
-- in the terminal's own (canonical) mode at 1024 bytes, and the demo pastes
-- longer prompts. Ctrl-C interrupts a turn; at the prompt it clears the line.

local uv = vim.uv
local env = vim.env

local BASE = (env.OTEL_EXPORTER_OTLP_ENDPOINT or ''):gsub('/+$', '')
local TOKEN = env.UP_TOKEN or ''
local SID = env.UP_SESSION or 'fake'
local NAME = env.UP_FAKE_NAME or 'fake agent'
local SCRIPT = vim.split(env.UP_FAKE_SCRIPT or '', ',', { trimempty = true })
local DEFAULT = env.UP_FAKE_DEFAULT or ''
local SPEED = tonumber(env.UP_FAKE_SPEED or '') or 1
local CWD = uv.cwd()
local MODEL = 'fake-1'

math.randomseed(uv.hrtime() % 2 ^ 31)
local function randint(a, b) return math.random(a, b) end
local function uniform(a, b) return a + (b - a) * math.random() end
local function choice(t) return t[math.random(#t)] end
local function round4(x) return math.floor(x * 10000 + 0.5) / 10000 end

-- ---- terminal -------------------------------------------------------------------------

local function c(code, s) return '\27[' .. code .. 'm' .. s .. '\27[0m' end
local DIM, BOLD, RED, GREEN, YELLOW, CYAN, MAG = '2', '1', '31', '32', '33', '36', '35'

local function write(s) io.stdout:write(s); io.stdout:flush() end
local function out(s) write((s or '') .. '\n') end

local function width()
  local tty = uv.guess_handle(1) == 'tty' and uv.new_tty(1, false)
  local w = tty and tty:get_winsize() or 80
  if tty then tty:close() end
  return math.max(40, math.min(100, w - 2))
end

local function ljust(s, w) return s .. string.rep(' ', math.max(0, w - vim.api.nvim_strwidth(s))) end
local function cut(s, w) return vim.fn.strcharpart(s, 0, w) end

-- ---- the keyboard: raw bytes, our own line editor, Ctrl-C as an interrupt ------------------

local stdin_tty = uv.guess_handle(0) == 'tty'
local input = stdin_tty and uv.new_tty(0, true) or uv.new_pipe(false)
if not stdin_tty then input:open(0) end
local inbuf, eof, interrupted = '', false, false
local reading = false -- at the prompt (the line editor handles Ctrl-C) or working

if stdin_tty then input:set_mode(1) end -- raw: ONLCR stays on, so '\n' still prints as a new line
input:read_start(function(err, data)
  if err or not data then eof = true return end
  -- Ctrl-C while working interrupts the turn; at the prompt the line editor sees it
  if reading then inbuf = inbuf .. data return end
  if data:find('\3', 1, true) then interrupted = true; data = data:gsub('\3', '') end
  inbuf = inbuf .. data
end)

local sigint = uv.new_signal()
sigint:start('sigint', function() interrupted = true end)

local function restore()
  pcall(function() if stdin_tty then input:set_mode(0) end end)
  pcall(uv.tty_reset_mode)
end

local INTERRUPT = {}

-- Wait ms, keeping the keyboard and signals live. Raises INTERRUPT on Ctrl-C.
local function pause(ms)
  vim.wait(ms, function() return interrupted end, 10)
  if interrupted then
    interrupted = false
    error(INTERRUPT, 0)
  end
end

-- One line typed at the prompt (nil at end of input). Echoes as it goes.
local function readline(prompt)
  write(prompt)
  reading = true
  local line = {}
  while true do
    while inbuf == '' and not eof do vim.wait(50, function() return inbuf ~= '' or eof end, 5) end
    if inbuf == '' and eof then reading = false return nil end
    local data = inbuf
    inbuf = ''
    local i = 1
    while i <= #data do
      local b = data:sub(i, i)
      if b == '\r' or b == '\n' then
        if b == '\r' and data:sub(i + 1, i + 1) == '\n' then i = i + 1 end
        inbuf = data:sub(i + 1) .. inbuf -- typed ahead: the next prompt's
        write('\n')
        reading = false
        return table.concat(line)
      elseif b == '\3' then -- Ctrl-C: drop the line, ask again
        line = {}
        write('^C\n' .. prompt)
      elseif b == '\4' and #line == 0 then -- Ctrl-D on an empty line: done
        reading = false
        return nil
      elseif b == '\127' or b == '\8' then
        if #line > 0 then
          table.remove(line)
          write('\8 \8')
        end
      elseif b == '\27' then -- an escape sequence (arrows...): skip it
        local seq = data:match('^\27%[[%d;]*[%a~]', i) or data:match('^\27.', i) or '\27'
        i = i + #seq - 1
      elseif b:byte() >= 32 then
        -- keep UTF-8 characters whole, so Backspace removes a character
        local n = b:byte() >= 240 and 4 or b:byte() >= 224 and 3 or b:byte() >= 192 and 2 or 1
        local ch = data:sub(i, i + n - 1)
        line[#line + 1] = ch
        write(ch)
        i = i + n - 1
      end
      i = i + 1
    end
  end
end

local SPIN = vim.fn.split('·✢✳✶✻✽✻✶✳✢', '\\zs')
local VERBS = { 'Thinking', 'Pondering', 'Scheming', 'Computing', 'Noodling', 'Percolating', 'Reticulating' }

-- Wait with a spinner line, like an agent thinking.
local function work(secs, verb)
  verb = verb or choice(VERBS)
  local t0 = uv.hrtime()
  local total = secs * SPEED * 1000
  local i = 0
  while true do
    local el = (uv.hrtime() - t0) / 1e6
    if el >= total then break end
    write(string.format('\r\27[2K%s %s %s', c(MAG, SPIN[i % #SPIN + 1]), c(MAG, verb .. '…'),
      c(DIM, string.format('(%ds · ctrl-c to interrupt)', math.floor(el / 1000)))))
    i = i + 1
    local ok, e = pcall(pause, math.min(100, total - el))
    if not ok then write('\r\27[2K') error(e, 0) end
  end
  write('\r\27[2K')
end

-- ---- telemetry ----------------------------------------------------------------------------

local host, port = BASE:match('^https?://([^/:]+):(%d+)')

-- POST JSON to ULTRAPROMPT's server and return the body. Plain HTTP over a
-- socket: it's on this machine and answers at once.
local function post(path, doc)
  if not host then return '' end
  local body = vim.json.encode(doc)
  local req = table.concat({
    'POST ', path, ' HTTP/1.1\r\n', 'Host: ', host, '\r\n', 'x-up-token: ', TOKEN, '\r\n',
    'Content-Type: application/json\r\n', 'Content-Length: ', #body, '\r\n', 'Connection: close\r\n\r\n', body,
  })
  local sock = uv.new_tcp()
  local resp, done = '', false
  sock:connect(host, tonumber(port), function(err)
    if err then done = true return end
    sock:write(req)
    sock:read_start(function(rerr, chunk)
      if rerr or not chunk then done = true return end
      resp = resp .. chunk
      local head, rest = resp:match('^(.-)\r\n\r\n(.*)$')
      local len = head and tonumber(head:lower():match('content%-length:%s*(%d+)'))
      if len and #rest >= len then done = true end
    end)
  end)
  vim.wait(3000, function() return done end, 1)
  if not sock:is_closing() then sock:close() end
  return resp:match('\r\n\r\n(.*)$') or ''
end

local function hook(kind, p)
  p = p or {}
  p.hook_event_name, p.session_id, p.cwd = kind, SID, CWD
  post('/hook', p)
end

local DOUBLES = { cost_usd = true }
local function otel_attr(k, v)
  if type(v) == 'boolean' then return { key = k, value = { boolValue = v } } end
  if type(v) == 'number' then
    if DOUBLES[k] or v ~= math.floor(v) then return { key = k, value = { doubleValue = v } } end
    return { key = k, value = { intValue = tostring(v) } }
  end
  return { key = k, value = { stringValue = tostring(v) } }
end

local function resource()
  return { attributes = { otel_attr('service.name', 'fake-agent'), otel_attr('session.id', SID) } }
end

local function now_ns()
  local s, us = uv.gettimeofday()
  return string.format('%d%06d000', s, us)
end

local function api_request(cost, tin, tout, cache)
  local attrs = {
    ['event.name'] = 'api_request', ['session.id'] = SID, model = MODEL, cost_usd = cost,
    input_tokens = tin, output_tokens = tout, cache_read_tokens = cache,
    cache_creation_tokens = randint(0, 2000), ttft_ms = randint(400, 1400), duration_ms = randint(1500, 6000),
  }
  local list = {}
  for k, v in pairs(attrs) do list[#list + 1] = otel_attr(k, v) end
  post('/v1/logs', { resourceLogs = { { resource = resource(), scopeLogs = { { logRecords = { {
    timeUnixNano = now_ns(), body = { stringValue = 'claude_code.api_request' }, attributes = list,
  } } } } } } })
end

local LOC = { added = 0, removed = 0 }
local function lines_metric(added, removed)
  LOC.added, LOC.removed = LOC.added + added, LOC.removed + removed
  local points = {}
  for _, t in ipairs({ 'added', 'removed' }) do
    points[#points + 1] = { asInt = tostring(LOC[t]), attributes = { otel_attr('type', t), otel_attr('session.id', SID) } }
  end
  post('/v1/metrics', { resourceMetrics = { { resource = resource(), scopeMetrics = { { metrics = { {
    name = 'claude_code.lines_of_code.count',
    sum = { aggregationTemporality = 2, isMonotonic = true, dataPoints = points },
  } } } } } } })
end

local STATE = { ctx = randint(8, 20), cost = 0, n = 0 }

local function status()
  local text = post('/status', { session_id = SID, model = { id = MODEL, display_name = 'Fake 1' },
    context_window = { used_percentage = STATE.ctx }, cost = { total_cost_usd = STATE.cost } })
  if text ~= '' then out(c(DIM, cut(vim.trim(text), width()))) end
end

-- ---- transcript --------------------------------------------------------------------------

local function tool_line(name, arg) out(string.format('%s %s(%s)', c(GREEN, '⏺'), c(BOLD, name), arg)) end
local function result(s, code) out(string.format('  %s  %s', c(DIM, '⎿'), c(code or DIM, s))) end
local function say(text) out(c(BOLD, '⏺') .. ' ' .. text); out() end

local function next_id()
  STATE.n = STATE.n + 1
  return string.format('toolu_fake_%s_%d', SID:sub(1, 8), STATE.n)
end

local function patch(added, removed, sample)
  local lines = {}
  if sample[1] then lines[#lines + 1] = ' ' .. sample[1] end
  for i = 0, removed - 1 do lines[#lines + 1] = '-old line ' .. i end
  for i = 0, added - 1 do lines[#lines + 1] = '+' .. (#sample > 0 and sample[i % #sample + 1] or ('new line ' .. i)) end
  return { { oldStart = 1, oldLines = removed + 1, newStart = 1, newLines = added + 1, lines = lines } }
end

local function ms_since(t0) return math.floor((uv.hrtime() - t0) / 1e6) end

-- PreToolUse -> (work) -> PostToolUse / PostToolUseFailure.
local function run_tool(name, inp, arg, secs, o)
  o = o or {}
  local tid = next_id()
  hook('PreToolUse', { tool_name = name, tool_input = inp, tool_use_id = tid })
  tool_line(name, arg)
  local t0 = uv.hrtime()
  local ok, e = pcall(work, secs, 'Running')
  if not ok then
    hook('PostToolUseFailure', { tool_name = name, tool_input = inp, tool_use_id = tid,
      error = 'Interrupted by user', is_interrupt = true, duration_ms = ms_since(t0) })
    error(e, 0)
  end
  if o.ok == false then
    hook('PostToolUseFailure', { tool_name = name, tool_input = inp, tool_use_id = tid,
      error = o.error or 'Exit code 1', duration_ms = ms_since(t0) })
  else
    hook('PostToolUse', { tool_name = name, tool_input = inp, tool_use_id = tid,
      tool_response = o.response or vim.empty_dict(), duration_ms = ms_since(t0) })
  end
  for _, l in ipairs(o.show or {}) do result(l[1], l[2]) end
  STATE.ctx = math.min(97, STATE.ctx + randint(1, 4))
end

local function api(cost)
  cost = cost or round4(uniform(0.002, 0.012))
  STATE.cost = STATE.cost + cost
  api_request(cost, randint(400, 3000), randint(100, 900), randint(20000, 70000))
end

-- steps -------------------------------------------------------------------------------------

local function s_read(path, n, secs)
  run_tool('Read', { file_path = CWD .. '/' .. path }, path, secs or 0.6,
    { response = { type = 'text', file = { filePath = path, numLines = n } }, show = { { 'Read ' .. n .. ' lines' } } })
end

local function s_grep(pattern, files, secs)
  run_tool('Grep', { pattern = pattern, path = CWD }, string.format('pattern: "%s"', pattern), secs or 0.5,
    { response = { numFiles = files }, show = { { 'Found ' .. files .. ' files' } } })
end

local function s_glob(pattern, n, secs)
  run_tool('Glob', { pattern = pattern }, string.format('pattern: "%s"', pattern), secs or 0.4,
    { response = { numFiles = n }, show = { { 'Found ' .. n .. ' files' } } })
end

local function s_edit(path, added, removed, sample, secs)
  local show = { { string.format('Updated %s with %d addition%s and %d removal%s', path,
    added, added ~= 1 and 's' or '', removed, removed ~= 1 and 's' or '') } }
  for k = 1, math.min(3, #sample) do show[#show + 1] = { '+ ' .. sample[k], GREEN } end
  if removed > 0 then show[#show + 1] = { '- old line 1', RED } end
  run_tool('Edit', { file_path = CWD .. '/' .. path, old_string = '…', new_string = '…' }, path, secs or 0.9,
    { response = { filePath = path, structuredPatch = patch(added, removed, sample) }, show = show })
  lines_metric(added, removed)
end

local function s_write(path, n, secs)
  local content = {}
  for i = 0, n - 1 do content[#content + 1] = 'line ' .. i .. '\n' end
  content = table.concat(content)
  run_tool('Write', { file_path = CWD .. '/' .. path, content = content }, path, secs or 0.8,
    { response = { type = 'create', filePath = path, content = content }, show = { { 'Wrote ' .. n .. ' lines to ' .. path } } })
  lines_metric(n, 0)
end

local function s_bash(cmd, ok, lines, secs)
  local show = {}
  for _, l in ipairs(lines) do show[#show + 1] = { l, ok and GREEN or RED } end
  run_tool('Bash', { command = cmd, description = cmd }, cmd, secs or 1.2, {
    ok = ok, response = { stdout = table.concat(lines, '\n'), stderr = '', interrupted = false },
    error = 'Exit code 1\n' .. table.concat(lines, '\n'), show = show,
  })
end

local function s_task(desc, secs)
  hook('SubagentStart', { agent_id = next_id(), agent_type = 'general-purpose' })
  tool_line('Task', desc)
  work(secs or 2.0, 'Delegating')
  hook('SubagentStop', { agent_id = string.format('toolu_fake_%s_%d', SID:sub(1, 8), STATE.n), agent_type = 'general-purpose' })
  result('Done (3 tool uses · 4.1k tokens)')
end

-- A tool that needs permission: waits for the user (or the demo) to answer.
local function s_ask(cmd, then_lines, secs)
  local tid = next_id()
  local inp = { command = cmd, description = cmd }
  hook('PreToolUse', { tool_name = 'Bash', tool_input = inp, tool_use_id = tid })
  tool_line('Bash', cmd)
  hook('PermissionRequest', { tool_name = 'Bash', tool_input = inp })
  hook('Notification', { notification_type = 'permission_prompt', message = 'Claude needs your permission to use Bash' })
  local w = math.min(60, width())
  out(c(YELLOW, '╭' .. string.rep('─', w - 2) .. '╮'))
  out(c(YELLOW, '│') .. c(BOLD, ljust(' Bash command', w - 2)) .. c(YELLOW, '│'))
  out(c(YELLOW, '│') .. ljust('   ' .. cmd, w - 2) .. c(YELLOW, '│'))
  out(c(YELLOW, '│') .. ljust(' Do you want to proceed?', w - 2) .. c(YELLOW, '│'))
  out(c(YELLOW, '│') .. ljust('   1. Yes      2. No', w - 2) .. c(YELLOW, '│'))
  out(c(YELLOW, '╰' .. string.rep('─', w - 2) .. '╯'))
  local t0 = uv.hrtime()
  local ans = readline(c(YELLOW, '❯ '))
  ans = ans and vim.trim(ans):lower() or 'n'
  if not vim.tbl_contains({ '1', 'y', 'yes', '' }, ans) then
    hook('PermissionDenied', { tool_name = 'Bash', tool_input = inp, tool_use_id = tid })
    hook('PostToolUseFailure', { tool_name = 'Bash', tool_input = inp, tool_use_id = tid, error = 'Permission denied', duration_ms = 0 })
    result('Denied. Skipping that.', YELLOW)
    return false
  end
  work(secs or 1.5, 'Running')
  hook('PostToolUse', { tool_name = 'Bash', tool_input = inp, tool_use_id = tid,
    tool_response = { stdout = table.concat(then_lines, '\n'), stderr = '', interrupted = false }, duration_ms = ms_since(t0) })
  for _, l in ipairs(then_lines) do result(l, GREEN) end
  return true
end

-- Context window fills up (reported through the status line).
local function s_ctx(pct)
  STATE.ctx = pct
  status()
end

local function s_compact()
  hook('PreCompact', { trigger = 'auto', custom_instructions = '' })
  out(c(DIM, '✻ Compacting conversation…'))
  work(1.5, 'Compacting')
  hook('PostCompact', { trigger = 'auto' })
  STATE.ctx = 18
  result('Compacted. Context back to 18%', CYAN)
  status()
end

local function s_swarm(n, secs)
  local ids = {}
  for i = 1, n do
    ids[i] = next_id()
    hook('SubagentStart', { agent_id = ids[i], agent_type = 'general-purpose' })
    tool_line('Task', string.format('subagent %d: explore part %d', i, i))
  end
  work(secs or 2.5, 'Delegating')
  for _, a in ipairs(ids) do hook('SubagentStop', { agent_id = a, agent_type = 'general-purpose' }) end
  result(n .. ' subagents done (11 tool uses · 38k tokens)')
end

local function s_web(url, secs)
  run_tool('WebFetch', { url = url, prompt = 'summarize' }, url, secs or 0.8,
    { response = { bytes = 48213, code = 200 }, show = { { 'Received 47KB (200 OK)' } } })
end

local function s_plan(secs)
  run_tool('ExitPlanMode', { plan = '1. migrate 2. test 3. ship' }, 'plan ready', secs or 0.5,
    { response = { approved = true }, show = { { 'User approved the plan', GREEN } } })
end

local function s_spend()
  local cost = tonumber(env.UP_FAKE_SPEND or '') or 0
  local tokens = math.floor(tonumber(env.UP_FAKE_TOKENS or '') or 0)
  if cost <= 0 and tokens <= 0 then return api() end
  STATE.cost = STATE.cost + cost
  local tin, tout = math.max(1000, math.floor(tokens / 10)), math.max(500, math.floor(tokens / 20))
  api_request(round4(cost), tin, tout, math.max(0, tokens - math.floor(tokens / 10) - math.floor(tokens / 20)))
end

-- ---- scenarios ----------------------------------------------------------------------------

local FILES = { 'src/app.ts', 'src/db.ts', 'src/routes/users.ts', 'lib/cache.py', 'cmd/main.go', 'README.md', 'src/utils/date.ts', 'web/index.html' }
local S = {}

function S.api()
  work(1.0); api(0.004)
  s_read('src/server.ts', 182)
  s_grep('app.use\\(', 4)
  work(0.8); api()
  s_edit('src/middleware/rate.ts', 42, 7, { 'export function rateLimit(opts) {', '  const bucket = new TokenBucket(opts)', '  return (req, res, next) => {' })
  s_write('test/rate.test.ts', 31)
  api()
  s_bash('npm test -- rate', false, { 'FAIL  test/rate.test.ts', '  ✕ refills tokens after the window (12 ms)', 'Tests: 1 failed, 6 passed' }, 2.0)
  work(1.2, 'Debugging'); api(0.009)
  s_edit('src/middleware/rate.ts', 5, 2, { '  const refill = Math.floor(elapsed / opts.window)', '  bucket.add(refill * opts.rate)' }, 0.7)
  s_bash('npm test -- rate', true, { 'PASS  test/rate.test.ts', 'Tests: 7 passed, 7 total' }, 1.8)
  api(0.008)
  say('Added a token-bucket rate limiter (`src/middleware/rate.ts`), wired it into the server, and covered it with 7 tests. All green.')
end

function S.frontend()
  work(0.8); api(0.003)
  s_glob('src/components/**/*.tsx', 23)
  s_read('src/components/Navbar.tsx', 140)
  work(0.6); api()
  s_edit('src/components/Navbar.tsx', 64, 12, { 'const [open, setOpen] = useState(false)', '<nav className={styles.nav} aria-label="main">', '<MenuButton onClick={() => setOpen(!open)} />' }, 1.1)
  s_edit('src/components/Navbar.module.css', 8, 3, { '.nav { position: sticky; top: 0 }', '@media (max-width: 640px) {' }, 0.6)
  s_bash('npm run lint', true, { '✔ No problems' }, 0.9)
  api(0.006)
  say('The navbar is now sticky and collapses into a menu button under 640px. Lint is clean.')
end

function S.infra()
  work(0.8); api(0.004)
  s_read('infra/main.tf', 96)
  s_edit('infra/main.tf', 6, 2, { 'version = "~> 5.40"', 'instance_type = "t4g.small"' }, 0.7)
  s_bash('terraform plan', true, { 'Plan: 0 to add, 2 to change, 0 to destroy.' }, 1.4)
  api()
  s_ask('terraform apply -auto-approve', { 'Apply complete! Resources: 0 added, 2 changed, 0 destroyed.' }, 2.0)
  api(0.005)
  say('Bumped the AWS provider to 5.40 and moved the instance to t4g.small. Applied: 2 resources changed.')
end

function S.random()
  work(uniform(0.6, 1.4)); api()
  for _ = 1, randint(2, 5) do
    local f = choice(FILES)
    local r = math.random()
    if r < 0.3 then s_read(f, randint(20, 400))
    elseif r < 0.45 then s_grep(choice({ 'TODO', 'export', 'def ', 'func ' }), randint(1, 12))
    elseif r < 0.75 then s_edit(f, randint(1, 40), randint(0, 12), { '// changed by a fake agent', 'return result' })
    elseif r < 0.9 then
      local ok = math.random() < 0.7
      s_bash('npm test', ok, { ok and 'Tests: 12 passed' or 'Tests: 1 failed, 11 passed' }, uniform(0.8, 2.0))
    else s_task('Explore the codebase', uniform(1.0, 2.5)) end
    if math.random() < 0.5 then work(uniform(0.3, 1.0)); api() end
  end
  say(choice({ 'Done.', 'All set. Nothing exploded.', 'Finished. That was easy.', 'Done, and the tests agree.' }))
end

-- Clean release: first-try tests, commit, push, PR (FIRST TRY, FLAWLESS, COMMITTED, SHIPPED, PR OPENED).
function S.ship()
  work(0.8); api()
  s_read('CHANGELOG.md', 80)
  s_edit('src/version.ts', 2, 1, { 'export const VERSION = "1.0.0"' }, 0.5)
  s_write('docs/release-notes.md', 40)
  s_edit('CHANGELOG.md', 14, 0, { '## 1.0.0', '- rate limiting', '- sticky navbar' }, 0.6)
  s_bash('npm test', true, { 'Tests: 48 passed, 48 total' }, 1.2)
  api()
  s_bash('git add -A && git commit -m "release 1.0.0"', true, { '[main 4f2c1aa] release 1.0.0', ' 4 files changed, 57 insertions(+), 1 deletion(-)' }, 0.6)
  s_bash('git push origin main', true, { 'To github.com:you/weekend-project.git', '   9b1e0c2..4f2c1aa  main -> main' }, 0.9)
  s_bash('gh pr create --fill', true, { 'https://github.com/you/weekend-project/pull/1' }, 0.8)
  api()
  say('Released 1.0.0: tests green, committed, pushed, and the PR is open.')
end

-- Everything goes wrong, loudly (TILT, danger, HUGE EDIT, MONSTER DIFF, DEMOLITION, BIG TURN).
function S.chaos()
  work(0.6); api()
  for _ = 1, 3 do
    s_bash('npm run build', false, { "error TS2345: Argument of type 'string' is not assignable", 'Found 1 error.' }, 0.6)
  end
  work(0.5, 'Panicking')
  s_bash('rm -rf build dist node_modules/.cache', true, {}, 0.4)
  s_edit('src/legacy/everything.ts', 230, 40, { '// rewritten from scratch', "export * from './new'" }, 0.9)
  s_edit('src/generated/schema.ts', 1100, 180, { 'export const schema = {', '  // 1,100 lines of generated types' }, 1.2)
  s_edit('src/old/kitchen-sink.ts', 20, 340, { '// what remains' }, 0.7)
  for i = 0, 8 do
    s_grep(string.format("import .* from './old/%d'", i), randint(1, 4), 0.12)
    s_read(string.format('src/old/part%d.ts', i), randint(20, 90), 0.12)
  end
  api()
  say('The build passes now. I deleted some things. You probably did not need them.')
end

-- Deep thinking: research, the web, a plan, a swarm, context filling up and a compaction, big spend.
function S.brain()
  work(0.6); api()
  for _, f in ipairs({ 'src/app.ts', 'src/db.ts', 'src/routes/users.ts', 'lib/cache.py', 'cmd/main.go', 'README.md' }) do
    s_read(f, randint(40, 300), 0.25)
  end
  s_web('https://docs.example.com/migrations')
  s_ctx(55)
  s_plan()
  s_swarm(3)
  s_ctx(78)
  work(0.6, 'Synthesizing')
  s_spend()
  s_ctx(93)
  s_compact()
  s_edit('src/db/migrate.ts', 36, 4, { 'export async function migrate(db) {', '  await db.schema.alter(…)' }, 0.6)
  say('Researched the migration, planned it, had three subagents map the codebase, and wrote it. Context got tight, so I compacted.')
end

function S.quick()
  work(0.4); api(0.002)
  s_edit(choice(FILES), randint(3, 12), randint(0, 3), { '// tweak' }, 0.3)
  say(choice({ 'Done.', 'Fixed.', 'Tweaked.', 'There you go.' }))
end

-- A longer turn (the demo interrupts this one).
function S.slow()
  work(2.0); api(0.003)
  s_read('src/app.ts', 120, 1.5)
  work(3.0, 'Overthinking')
  say('Done, eventually.')
end

-- Same fixed timing in every agent, so they finish together (TRIPLE KILL).
function S.finale()
  work(0.5, 'Shipping')
  s_edit('src/final.ts', 5, 1, { '// the last line of the weekend' }, 0.4)
  s_bash('npm test', true, { 'Tests: 52 passed, 52 total' }, 0.6)
  say('Shipped.')
end

-- ---- main loop --------------------------------------------------------------------------

local function header()
  local w = math.min(60, width())
  out(c(MAG, '╭' .. string.rep('─', w - 2) .. '╮'))
  out(c(MAG, '│') .. c(BOLD, ljust(' ✻ fake agent · ' .. NAME, w - 2)) .. c(MAG, '│'))
  out(c(MAG, '│') .. c(DIM, ljust(' scripted for demos: no model, no tokens, $0.00', w - 2)) .. c(MAG, '│'))
  out(c(MAG, '│') .. c(DIM, ljust(cut(' cwd: ' .. CWD, w - 2), w - 2)) .. c(MAG, '│'))
  out(c(MAG, '╰' .. string.rep('─', w - 2) .. '╯'))
  out()
end

local function main()
  header()
  hook('SessionStart', { source = 'startup', model = MODEL })
  status()
  while true do
    interrupted = false
    local prompt = readline(c(BOLD, '❯ '))
    if not prompt then
      hook('SessionEnd', { reason = 'exit' })
      return
    end
    if vim.trim(prompt) ~= '' then
      out()
      hook('UserPromptSubmit', { prompt = prompt })
      local name = table.remove(SCRIPT, 1) or DEFAULT
      local ok, e = pcall(S[name] or S.random)
      if ok then
        hook('Stop', { stop_hook_active = false })
      elseif e == INTERRUPT then
        write('\r\27[2K')
        result('Interrupted by user', RED)
        hook('Interrupt')
      else
        restore()
        error(e, 0)
      end
      status()
      out()
    end
  end
end

local ok, e = pcall(main)
restore()
if not ok then
  io.stderr:write('fake agent: ' .. tostring(e) .. '\n')
  os.exit(1)
end
os.exit(0)
