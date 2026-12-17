-- Telemetry sources for Claude Code sessions, all into the event bus.
--
--   hooks   HTTP hooks (`--settings`) POST every event to our local server.
--           Answered with an empty 200 = no decision, so they never change
--           Claude's behavior. Left out on purpose: WorktreeCreate/Remove (a
--           hook *replaces* git worktree handling), MessageDisplay (Claude
--           waits on it before showing text), Elicitation*, ConfigChange,
--           UserPromptExpansion, PreSkillShellCommand, PreModelSwitch.
--   otel    Claude Code's OpenTelemetry (env for our sessions only) exports
--           metrics and events as OTLP/HTTP JSON to the same server.
--   status  the status-line command posts its JSON (context window, cost,
--           rate limits) and shows whatever we answer.

local server = require('up.server')
local otlp = require('up.otlp')
local events = require('up.events')
local M = {}

M.EVENTS = {
  'SessionStart', 'Setup', 'InstructionsLoaded', 'UserPromptSubmit', 'PreToolUse', 'PermissionRequest',
  'PostToolUse', 'PostToolUseFailure', 'PostToolBatch', 'PermissionDenied', 'Notification',
  'SubagentStart', 'SubagentStop', 'TaskCreated', 'TaskCompleted', 'Stop', 'StopFailure',
  'TeammateIdle', 'CwdChanged', 'FileChanged', 'DirectoryAdded', 'PreCompact', 'PostCompact',
  'PostModelSwitch', 'SessionEnd',
}
-- events that need a newer Claude Code than some installs have
M.SINCE = { Interrupt = '2.1.335' }
local TOOL_EVENTS = { PreToolUse = true, PostToolUse = true, PostToolUseFailure = true, PermissionRequest = true, PermissionDenied = true }
-- Events that only accept command hooks: post with curl in the background
-- (async, output discarded, so nothing reaches Claude's context).
local COMMAND_ONLY = { SessionStart = true, Setup = true }

-- JSON with `null` as nil (vim.NIL is truthy and not a number)
local function decode(body) return vim.json.decode(body, { luanil = { object = true, array = true } }) end

-- StatusLine handler (msg) -> text shown in Claude's status line
M.status_text = function() return '' end

local function vcmp(a, b)
  local x, y = vim.split(a, '.', { plain = true }), vim.split(b, '.', { plain = true })
  for i = 1, 3 do
    local p, q = tonumber(x[i]) or 0, tonumber(y[i]) or 0
    if p ~= q then return p < q and -1 or 1 end
  end
  return 0
end

-- Installed Claude Code version (probed once, with a timeout).
function M.claude_version(bin)
  if M._version == nil then
    local ok, res = pcall(function() return vim.system({ bin or 'claude', '--version' }, { text = true }):wait(5000) end)
    M._version = ok and res and res.stdout and res.stdout:match('(%d+%.%d+%.%d+)') or false
  end
  return M._version or nil
end

function M.event_list(version)
  local list = vim.list_extend({}, M.EVENTS)
  for ev, since in pairs(M.SINCE) do
    if version and vcmp(version, since) >= 0 then list[#list + 1] = ev end
  end
  return list
end

function M.start()
  if M.started then return server.port end
  server.start()
  server.route('/hook', {
    handler = function(body)
      local p = decode(body)
      events.emit({ src = 'hook', sid = p.session_id, kind = p.hook_event_name or 'unknown', d = events.slim_hook(p), raw = p })
    end,
  })
  server.route('/status', {
    reply = true,
    handler = function(body)
      local p = decode(body)
      events.emit({ src = 'status', sid = p.session_id, kind = 'StatusLine', d = p })
      return M.status_text(p)
    end,
  })
  server.route('/v1/logs', {
    ack = '{}',
    handler = function(body)
      for _, rec in ipairs(otlp.logs(decode(body))) do
        events.emit({ src = 'otel', sid = rec.attrs['session.id'] or rec.resource['session.id'], kind = rec.name, d = events.slim_otel(rec.attrs), raw = rec.attrs })
      end
    end,
  })
  server.route('/v1/metrics', {
    ack = '{}',
    handler = function(body)
      for _, pt in ipairs(otlp.metrics(decode(body))) do
        local d = vim.tbl_extend('force', events.slim_otel(pt.attrs), { value = pt.value })
        events.emit({ src = 'metric', sid = pt.attrs['session.id'] or pt.resource['session.id'], kind = pt.name, d = d })
      end
    end,
  })
  server.route('/v1/traces', { ack = '{}', handler = function() end })
  M.started = true
  return server.port
end

-- JSON for `claude --settings`.
function M.settings(version)
  M.start()
  local hooks = {}
  local post = string.format(
    [[curl -s --max-time 3 -H "x-up-token: $UP_TOKEN" --data-binary @- %s >/dev/null 2>&1 || true]], server.url('/hook'))
  for _, ev in ipairs(M.event_list(version)) do
    local hook = COMMAND_ONLY[ev] and { type = 'command', command = post, async = true, timeout = 5 } or {
      type = 'http', url = server.url('/hook'), timeout = 3,
      headers = { ['x-up-token'] = '$UP_TOKEN' }, allowedEnvVars = { 'UP_TOKEN' },
    }
    local entry = { hooks = { hook } }
    if TOOL_EVENTS[ev] then entry.matcher = '*' end
    hooks[ev] = { entry }
  end
  local status = string.format(
    [[curl -s --max-time 2 -H "x-up-token: $UP_TOKEN" --data-binary @- %s 2>/dev/null || true]], server.url('/status'))
  return vim.json.encode({ hooks = hooks, statusLine = { type = 'command', command = status, padding = 0 } })
end

-- Environment for a session we launch: the token, plus OpenTelemetry pointed
-- at our server (only this process tree; the user's own setup is untouched).
function M.env()
  M.start()
  return {
    UP_TOKEN = server.token,
    CLAUDE_CODE_ENABLE_TELEMETRY = '1',
    OTEL_METRICS_EXPORTER = 'otlp',
    OTEL_LOGS_EXPORTER = 'otlp',
    OTEL_EXPORTER_OTLP_PROTOCOL = 'http/json',
    OTEL_EXPORTER_OTLP_ENDPOINT = server.url(''),
    OTEL_EXPORTER_OTLP_HEADERS = 'x-up-token=' .. server.token,
    OTEL_METRIC_EXPORT_INTERVAL = '2000',
    OTEL_LOGS_EXPORT_INTERVAL = '1000',
  }
end

-- Lines added/removed from a PostToolUse payload (Edit/Write/MultiEdit).
function M.diff_size(p)
  local res = p.tool_response
  if type(res) ~= 'table' then return nil end
  local added, removed = 0, 0
  if type(res.structuredPatch) == 'table' and #res.structuredPatch > 0 then
    for _, hunk in ipairs(res.structuredPatch) do
      for _, l in ipairs(hunk.lines or {}) do
        local c = l:sub(1, 1)
        if c == '+' then added = added + 1 elseif c == '-' then removed = removed + 1 end
      end
    end
    return { added = added, removed = removed }
  end
  if res.type == 'create' and type(res.content) == 'string' then
    local _, n = res.content:gsub('\n', '')
    if #res.content > 0 and res.content:sub(-1) ~= '\n' then n = n + 1 end
    return { added = n, removed = 0 }
  end
  return nil
end

return M
