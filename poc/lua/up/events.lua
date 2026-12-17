-- The event bus: every telemetry source is normalized into
--   { t = epoch ms, sid = session id, src = 'hook'|'otel'|'metric'|'status'|'up',
--     kind = 'PostToolUse' | 'api_request' | 'claude_code.cost.usage' | ..., d = data }
-- and handed to subscribers, then appended to a daily JSONL log on disk
-- (~/.local/state/<app>/telemetry/events-YYYY-MM-DD.jsonl). Large fields are
-- trimmed before logging: tool outputs keep sizes and diff counts, not content.

local uv = vim.uv
local M = { subs = {}, recent = {}, count = 0 }
M.RECENT = 400

local dir
function M.dir()
  if not dir then
    dir = vim.fn.stdpath('state') .. '/telemetry'
    vim.fn.mkdir(dir, 'p')
  end
  return dir
end

-- fn(event) for kind ('*' for everything)
function M.on(kind, fn)
  M.subs[kind] = M.subs[kind] or {}
  table.insert(M.subs[kind], fn)
  return fn
end

function M.off(kind, fn)
  for i, f in ipairs(M.subs[kind] or {}) do
    if f == fn then table.remove(M.subs[kind], i) return end
  end
end

-- ---- trimming for the log --------------------------------------------------

local function clip(s, n)
  if type(s) ~= 'string' then return s end
  return #s > n and (s:sub(1, n) .. '…') or s
end

local function trim(v, depth)
  depth = depth or 0
  if type(v) == 'string' then return clip(v, 300) end
  if type(v) ~= 'table' or depth > 3 then return type(v) == 'table' and '{…}' or v end
  local out, n = {}, 0
  for k, x in pairs(v) do
    n = n + 1
    if n > 40 then out['…'] = true break end
    out[k] = trim(x, depth + 1)
  end
  return out
end

-- Keep what telemetry needs from a hook payload, drop bulky content.
function M.slim_hook(p)
  local d = {}
  for k, v in pairs(p) do
    if k ~= 'tool_response' and k ~= 'tool_input' and k ~= 'transcript_path' then d[k] = trim(v) end
  end
  if p.prompt then d.prompt = clip(p.prompt, 200); d.prompt_len = #p.prompt end
  if type(p.tool_input) == 'table' then
    local ti = {}
    for _, k in ipairs({ 'file_path', 'command', 'pattern', 'path', 'description', 'url', 'query', 'subagent_type', 'notebook_path' }) do
      if p.tool_input[k] ~= nil then ti[k] = clip(tostring(p.tool_input[k]), 300) end
    end
    d.tool_input = ti
  end
  local r = p.tool_response
  if r ~= nil then
    local tr = { size = #vim.json.encode(r) }
    if type(r) == 'table' then
      tr.type = r.type
      tr.interrupted = r.interrupted
      tr.exit_code = r.exitCode or r.exit_code
      if type(r.stdout) == 'string' then tr.stdout_tail = clip(r.stdout:sub(-200), 200) end
      if type(r.stderr) == 'string' and #r.stderr > 0 then tr.stderr_tail = clip(r.stderr:sub(-200), 200) end
    end
    d.tool_response = tr
  end
  return d
end

-- OpenTelemetry attributes for the log: no account identity (email, ids,
-- org) and no full prompt/response text (lengths are kept). Live handlers
-- still get everything in ev.raw.
local OTEL_TEXT = { prompt = true, prompt_text = true, response = true, ['message.content'] = true }
function M.slim_otel(a)
  local d = {}
  for k, v in pairs(a) do
    if not (k:find('^user%.') or k:find('^organization%.') or k:find('^anthropic%.') or OTEL_TEXT[k]) then d[k] = trim(v) end
  end
  return d
end

-- ---- persistence ------------------------------------------------------------

local pending, flush_timer = {}, nil
local function flush()
  if #pending == 0 then return end
  local lines = table.concat(pending, '\n') .. '\n'
  pending = {}
  local path = string.format('%s/events-%s.jsonl', M.dir(), os.date('%Y-%m-%d'))
  local fd = uv.fs_open(path, 'a', 420)
  if fd then uv.fs_write(fd, lines, -1); uv.fs_close(fd) end
end
M.flush = flush

local persist = true
function M.persist(on) persist = on end

function M.emit(ev)
  if not ev.t then
    local s, us = uv.gettimeofday()
    ev.t = s * 1000 + math.floor(us / 1000)
  end
  M.count = M.count + 1
  table.insert(M.recent, ev)
  if #M.recent > M.RECENT then table.remove(M.recent, 1) end
  for _, key in ipairs({ ev.kind, '*' }) do
    for _, fn in ipairs(M.subs[key] or {}) do
      local ok, e = pcall(fn, ev)
      if not ok then vim.notify('ultraprompt event handler (' .. ev.kind .. '): ' .. tostring(e), vim.log.levels.WARN) end
    end
  end
  ev.raw = nil -- full payloads (file contents...) are for live handlers only
  if persist and ev.src ~= 'status' then
    local ok, line = pcall(vim.json.encode, { t = ev.t, sid = ev.sid, src = ev.src, kind = ev.kind, d = ev.d })
    if ok then pending[#pending + 1] = line end
    -- one write a second at most, and no timer at all while nothing happens
    if not flush_timer then flush_timer = uv.new_timer() end
    if not flush_timer:is_active() then flush_timer:start(1000, 0, vim.schedule_wrap(flush)) end
  end
end

vim.api.nvim_create_autocmd('VimLeavePre', { callback = flush })

return M
