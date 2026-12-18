-- Telemetry aggregation: live state per session, counters per session /
-- today / all time (today and all-time persisted), and per-minute series for
-- sparklines. Fed entirely by the event bus.

local events = require('up.events')
local uv = vim.uv
local M = { sessions = {}, minutes = {} }

local function bucket()
  return {
    prompts = 0, turns = 0, turn_ms = 0, turn_max_ms = 0, stop_failures = 0, interrupts = 0,
    tools = 0, tool_fail = 0, tool_ms = 0, by_tool = {},
    added = 0, removed = 0, files = 0, bash = 0, tests = 0, tests_pass = 0, tests_fail = 0,
    perm_asks = 0, perm_wait_ms = 0, perm_denied = 0, subagents = 0, compactions = 0,
    tasks_done = 0, api = 0, api_errors = 0, cost = 0, tok_in = 0, tok_out = 0,
    tok_cache_read = 0, tok_cache_write = 0, ttft_ms = 0, api_ms = 0,
    loc_added = 0, loc_removed = 0, commits = 0, prs = 0, active_s = 0,
  }
end
M.bucket = bucket

local function today() return os.date('%Y-%m-%d') end
M.store = { version = 1, alltime = bucket(), days = {} }

function M.today()
  local d = today()
  M.store.days[d] = M.store.days[d] or bucket()
  return M.store.days[d]
end

-- live per-session record
function M.session(sid)
  if not sid then return nil end
  local s = M.sessions[sid]
  if not s then
    s = { sid = sid, b = bucket(), state = 'idle', files = {}, pending = {}, turn = nil, last = nil, tool = nil, ctx = nil, model = nil }
    M.sessions[sid] = s
  end
  return s
end

-- add to session, today and all-time buckets
local function add(s, field, n)
  n = n or 1
  if s then s.b[field] = (s.b[field] or 0) + n end
  local t = M.today()
  t[field] = (t[field] or 0) + n
  M.store.alltime[field] = (M.store.alltime[field] or 0) + n
end

local function add_tool(s, name, ok, ms)
  for _, b in ipairs({ s and s.b, M.today(), M.store.alltime }) do
    if b then
      local bt = b.by_tool[name] or { n = 0, fail = 0, ms = 0, max_ms = 0 }
      bt.n = bt.n + 1
      if not ok then bt.fail = bt.fail + 1 end
      if ms then bt.ms = bt.ms + ms; bt.max_ms = math.max(bt.max_ms, ms) end
      b.by_tool[name] = bt
    end
  end
end

-- per-minute series (last 60 minutes) for sparklines
local function minute(field, n)
  local m = math.floor(os.time() / 60)
  local row = M.minutes[m]
  if not row then
    row = {}
    M.minutes[m] = row
    for k in pairs(M.minutes) do if k < m - 60 then M.minutes[k] = nil end end
  end
  row[field] = (row[field] or 0) + (n or 1)
end

function M.series(field, n)
  local now = math.floor(os.time() / 60)
  local out = {}
  for i = n - 1, 0, -1 do out[#out + 1] = (M.minutes[now - i] or {})[field] or 0 end
  return out
end

-- prompts in the last `secs` seconds (all sessions)
M.prompt_times = {}
function M.rate(secs)
  local cutoff = uv.now() - secs * 1000
  local n = 0
  for i = #M.prompt_times, 1, -1 do
    if M.prompt_times[i] < cutoff then break end
    n = n + 1
  end
  return n
end

local TEST_PATTERNS = {
  '%f[%w]npm%s+run%s+test', '%f[%w]npm%s+test', '%f[%w]pnpm%s+test', '%f[%w]yarn%s+test', '%f[%w]bun%s+test',
  '%f[%w]pytest', 'python3?%s+%-m%s+pytest', '%f[%w]go%s+test', '%f[%w]cargo%s+test', '%f[%w]jest',
  '%f[%w]vitest', '%f[%w]mocha', '%f[%w]rspec', '%f[%w]make%s+test', 'node%s+%-%-test', '%f[%w]deno%s+test',
  '%f[%w]mvn%s+test', '%f[%w]gradle%S*%s+test', '%f[%w]ctest', '%f[%w]phpunit', 'tests?/run',
}
function M.is_test(cmd)
  if type(cmd) ~= 'string' then return false end
  for _, p in ipairs(TEST_PATTERNS) do if cmd:find(p) then return true end end
  return false
end

local function summary(name, input)
  input = input or {}
  local v = input.file_path or input.notebook_path or input.command or input.pattern or input.description or input.url or input.query or input.path or ''
  v = tostring(v):gsub('\n.*', '')
  if input.file_path then v = vim.fn.fnamemodify(v, ':t') end
  return v
end
M.summary = summary

local function set_state(s, state)
  if s.state ~= state then
    s.state = state
    s.state_since = uv.now()
    events.emit({ src = 'up', sid = s.sid, kind = 'up.state', d = { state = state } })
  end
end
M.set_state = set_state

-- ---- event handling -----------------------------------------------------------

local H = {}

H.SessionStart = function(s, e) s.model = e.d.model or s.model; set_state(s, 'idle') end

H.UserPromptSubmit = function(s, e)
  add(s, 'prompts'); minute('prompts')
  table.insert(M.prompt_times, uv.now())
  if #M.prompt_times > 500 then table.remove(M.prompt_times, 1) end
  s.turn = { start = uv.now(), tools = 0, fail = 0, added = 0, removed = 0, cost = 0, tokens = 0 }
  set_state(s, 'busy')
end

local function end_wait(s)
  if s.state == 'waiting' and s.wait_start then
    add(s, 'perm_wait_ms', uv.now() - s.wait_start)
    s.wait_start = nil
    set_state(s, 'busy')
  end
end

H.PreToolUse = function(s, e)
  end_wait(s)
  local p = e.raw or {}
  s.tool = { name = p.tool_name, summary = summary(p.tool_name, p.tool_input), start = uv.now() }
  if p.tool_use_id then s.pending[p.tool_use_id] = { start = uv.now(), name = p.tool_name, input = p.tool_input } end
  if s.state ~= 'busy' then set_state(s, 'busy') end
end

local function tool_done(s, e, ok)
  end_wait(s)
  local p = e.raw or {}
  local pend = p.tool_use_id and s.pending[p.tool_use_id]
  if p.tool_use_id then s.pending[p.tool_use_id] = nil end
  -- Claude reports the tool's own duration; fall back to our Pre->Post timing
  local ms = tonumber(p.duration_ms) or (pend and (uv.now() - pend.start)) or nil
  local name = p.tool_name or (pend and pend.name) or '?'
  if not ok and p.is_interrupt then
    -- Esc during a tool call (the Interrupt hook needs a newer Claude Code)
    add(s, 'interrupts')
    events.emit({ src = 'up', sid = s.sid, kind = 'up.interrupt', d = { tool = p.tool_name } })
  end
  add(s, 'tools'); minute('tools')
  if ms then add(s, 'tool_ms', ms) end
  if not ok then add(s, 'tool_fail') end
  add_tool(s, name, ok, ms)
  if s.turn then s.turn.tools = s.turn.tools + 1; if not ok then s.turn.fail = s.turn.fail + 1 end end
  local input = p.tool_input or (pend and pend.input) or {}
  local diff = ok and require('up.telemetry').diff_size(p) or nil
  if diff then
    add(s, 'added', diff.added); add(s, 'removed', diff.removed); minute('lines', diff.added + diff.removed)
    if s.turn then s.turn.added = s.turn.added + diff.added; s.turn.removed = s.turn.removed + diff.removed end
  end
  if input.file_path and (name == 'Edit' or name == 'Write' or name == 'MultiEdit' or name == 'NotebookEdit') and not s.files[input.file_path] then
    s.files[input.file_path] = true
    add(s, 'files')
  end
  local test = false
  if name == 'Bash' then
    add(s, 'bash')
    if M.is_test(input.command) then
      test = true
      add(s, 'tests')
      add(s, ok and 'tests_pass' or 'tests_fail')
    end
  end
  s.last = { name = name, summary = summary(name, input), ok = ok, ms = ms, diff = diff, at = uv.now(),
    error = not ok and (p.error or p.tool_error) or nil }
  s.tool = nil
  events.emit({ src = 'up', sid = s.sid, kind = 'up.tool', d = { name = name, ok = ok, ms = ms, diff = diff, test = test, summary = s.last.summary } })
end
H.PostToolUse = function(s, e) tool_done(s, e, true) end
H.PostToolUseFailure = function(s, e) tool_done(s, e, false) end

H.PermissionRequest = function(s, e)
  add(s, 'perm_asks')
  s.wait_start = uv.now()
  s.waiting_for = (e.raw or {}).tool_name
  set_state(s, 'waiting')
end
H.PermissionDenied = function(s) add(s, 'perm_denied'); end_wait(s) end
H.Notification = function(s, e)
  local t = e.d.notification_type
  if t == 'permission_prompt' or t == 'elicitation_dialog' or t == 'elicitation_url_dialog' or t == 'agent_needs_input' then
    if s.state ~= 'waiting' then s.wait_start = uv.now(); set_state(s, 'waiting') end
  end
end
H.SubagentStart = function(s) add(s, 'subagents'); s.subagents_live = (s.subagents_live or 0) + 1 end
H.SubagentStop = function(s) s.subagents_live = math.max(0, (s.subagents_live or 1) - 1) end
H.PreCompact = function(s) add(s, 'compactions'); s.compacting = true end
H.PostCompact = function(s) s.compacting = false end
H.TaskCompleted = function(s) add(s, 'tasks_done') end

local function end_turn(s, outcome)
  end_wait(s)
  local t = s.turn
  s.turn = nil
  s.tool = nil
  if t then
    local ms = uv.now() - t.start
    add(s, 'turn_ms', ms)
    for _, b in ipairs({ s.b, M.today(), M.store.alltime }) do b.turn_max_ms = math.max(b.turn_max_ms or 0, ms) end
    t.ms = ms
  end
  s.last_turn = t
  return t
end

H.Stop = function(s)
  add(s, 'turns')
  local t = end_turn(s)
  set_state(s, 'done')
  events.emit({ src = 'up', sid = s.sid, kind = 'up.turn_done', d = t or {} })
end
H.StopFailure = function(s, e)
  add(s, 'stop_failures')
  local t = end_turn(s)
  set_state(s, 'error')
  events.emit({ src = 'up', sid = s.sid, kind = 'up.turn_failed', d = vim.tbl_extend('force', t or {}, { error = e.d.error or e.d.reason }) })
end
H.Interrupt = function(s) add(s, 'interrupts'); end_turn(s); set_state(s, 'idle') end
-- The conversation ended, not always the program: /resume and /clear move on to
-- another one in the same process. A card is 'exited' when its process is
-- (sessions.lua's on_exit); without a live one, take the event's word for it.
H.SessionEnd = function(s)
  local card = require('up.sessions').by_id[s.sid]
  if not card or card.exited then return set_state(s, 'exited') end
  s.turn, s.tool, s.pending, s.wait_start = nil, nil, {}, nil
  if s.state ~= 'idle' then set_state(s, 'idle') end
end

-- OpenTelemetry events
H.api_request = function(s, e)
  local d = e.d
  add(s, 'api')
  add(s, 'cost', d.cost_usd or 0)
  add(s, 'tok_in', d.input_tokens or 0)
  add(s, 'tok_out', d.output_tokens or 0)
  add(s, 'tok_cache_read', d.cache_read_tokens or 0)
  add(s, 'tok_cache_write', d.cache_creation_tokens or 0)
  add(s, 'ttft_ms', d.ttft_ms or 0)
  add(s, 'api_ms', d.duration_ms or 0)
  minute('tokens', (d.input_tokens or 0) + (d.output_tokens or 0) + (d.cache_read_tokens or 0) + (d.cache_creation_tokens or 0))
  minute('cost', d.cost_usd or 0)
  if s then
    s.model = d.model or s.model
    if s.turn then
      s.turn.cost = s.turn.cost + (d.cost_usd or 0)
      s.turn.tokens = s.turn.tokens + (d.input_tokens or 0) + (d.output_tokens or 0)
    end
  end
end
H.api_error = function(s) add(s, 'api_errors') end

-- OpenTelemetry metrics (deltas)
H['claude_code.lines_of_code.count'] = function(s, e)
  add(s, e.d.type == 'removed' and 'loc_removed' or 'loc_added', e.d.value or 0)
end
H['claude_code.commit.count'] = function(s, e) add(s, 'commits', e.d.value or 0) end
H['claude_code.pull_request.count'] = function(s, e) add(s, 'prs', e.d.value or 0) end
H['claude_code.active_time.total'] = function(s, e) add(s, 'active_s', e.d.value or 0) end

-- status line: context window, cost, rate limits
H.StatusLine = function(s, e)
  if not s then return end
  local d = e.d
  local cw = d.context_window
  if type(cw) == 'table' then
    s.ctx = cw.used_percentage or cw.usedPercentage
    if not s.ctx and cw.context_window_size and cw.total_input_tokens then
      s.ctx = 100 * cw.total_input_tokens / cw.context_window_size
    end
  end
  if type(d.model) == 'table' then s.model = d.model.display_name or d.model.id or s.model end
  s.rate_limits = d.rate_limits
end

function M.handle(e)
  local fn = H[e.kind]
  if not fn then return end
  fn(e.sid and M.session(e.sid) or nil, e)
  M.dirty()
end

-- ---- persistence ----------------------------------------------------------------

local function path() return events.dir() .. '/stats.json' end

function M.load()
  local f = io.open(path(), 'r')
  if not f then return end
  local ok, data = pcall(vim.json.decode, f:read('*a'))
  f:close()
  if ok and type(data) == 'table' and data.alltime then
    M.store.alltime = vim.tbl_extend('keep', data.alltime, bucket())
    M.store.days = data.days or {}
    for d, b in pairs(M.store.days) do M.store.days[d] = vim.tbl_extend('keep', b, bucket()) end
  end
end

M.persist = true
function M.save()
  if not M.persist then return end
  -- keep the last 90 days
  local keys = vim.tbl_keys(M.store.days)
  table.sort(keys)
  for i = 1, #keys - 90 do M.store.days[keys[i]] = nil end
  local tmp = path() .. '.tmp'
  local f = io.open(tmp, 'w')
  if not f then return end
  f:write(vim.json.encode(M.store))
  f:close()
  os.rename(tmp, path())
end

local save_timer
function M.dirty()
  if save_timer then return end
  save_timer = uv.new_timer()
  save_timer:start(2000, 0, vim.schedule_wrap(function()
    save_timer:close()
    save_timer = nil
    M.save()
  end))
end

function M.setup()
  if M._setup then return end
  M._setup = true
  M.load()
  events.on('*', M.handle)
  vim.api.nvim_create_autocmd('VimLeavePre', { callback = M.save })
end

return M
