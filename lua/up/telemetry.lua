-- Telemetry: one local server (up.server) that every agent session reports
-- to, turned into events on the bus. Nothing leaves the machine.
--
--   /hook          Claude Code-shaped hook payloads (session_id inside):
--                  Claude Code itself and the fake agent
--   /hook/<agent>  hooks from other CLIs, turned into the same shape by that
--                  agent's normalize(); the session is the x-up-session header
--   /status        status-line requests (context window, cost, rate limits)
--   /v1/logs, /v1/metrics   OpenTelemetry (OTLP/HTTP JSON)
--
-- What each CLI sends, and how it gets told to, is in its adapter
-- (lua/up/agents/).

local server = require('up.server')
local otlp = require('up.otlp')
local events = require('up.events')
local M = {}

-- JSON with `null` as nil (vim.NIL is truthy and not a number)
local function decode(body) return vim.json.decode(body, { luanil = { object = true, array = true } }) end

-- StatusLine handler (msg, card id) -> text shown in the agent's status line
M.status_text = function() return '' end

-- Hooks from another CLI: its adapter turns the payload into bus events
-- (Claude Code's vocabulary). Our session id comes in the x-up-session header
-- (the hook shim sends $UP_SESSION), unless normalize() set one.
local function agent_hook(a)
  return {
    handler = function(body, req)
      local sid = req and req.headers and req.headers['x-up-session']
      for _, e in ipairs(a.normalize(decode(body), req) or {}) do
        e.sid = e.sid or sid
        e.src = e.src or 'hook'
        e.agent = a.name
        if e.raw and not e.d then e.d = events.slim_hook(e.raw) end
        events.emit(e)
      end
    end,
  }
end

-- Listen for an agent's hooks at /hook/<name> (agents with a normalize()).
function M.add_agent(a)
  if M.started and a.normalize then server.route('/hook/' .. a.name, agent_hook(a)) end
end

-- Claude Code changes its session id inside one process (/resume, /clear), so
-- its hooks and status line also send ours (x-up-session: the card's id).
-- Everything is filed under the card; OpenTelemetry only knows Claude's id, so
-- the pairs seen on hooks translate that. The card remembers the conversation
-- it is on now (s.native), for bringing it back later.
M.alias = {} -- Claude's id -> the card's id
-- The card `ours` is on conversation `native` from now on.
function M.on_conversation(ours, native)
  local s = require('up.sessions').by_id[ours]
  if not s or s.native == native then return end
  s.native = native
  events.emit({ src = 'up', kind = 'up.session_list', d = { moved = s.name } }) -- saves the workspace
end
local function card_id(native, req, ending)
  local ours = req and req.headers and req.headers['x-up-session']
  if not ours or ours == '' then return native and M.alias[native] or native end
  if native then
    M.alias[native] = ours
    if not ending then M.on_conversation(ours, native) end -- a SessionEnd names the one it leaves
  end
  return ours
end

function M.start()
  if M.started then return server.port end
  server.start()
  server.route('/hook', {
    handler = function(body, req)
      local p = decode(body)
      local sid = card_id(p.session_id, req, p.hook_event_name == 'SessionEnd')
      events.emit({ src = 'hook', sid = sid, kind = p.hook_event_name or 'unknown', d = events.slim_hook(p), raw = p })
    end,
  })
  server.route('/status', {
    reply = true,
    handler = function(body, req)
      local p = decode(body)
      local sid = card_id(p.session_id, req, true)
      events.emit({ src = 'status', sid = sid, kind = 'StatusLine', d = p })
      return M.status_text(p, sid)
    end,
  })
  server.route('/v1/logs', {
    ack = '{}',
    handler = function(body)
      for _, rec in ipairs(otlp.logs(decode(body))) do
        events.emit({ src = 'otel', sid = card_id(rec.attrs['session.id'] or rec.resource['session.id']), kind = rec.name, d = events.slim_otel(rec.attrs), raw = rec.attrs })
      end
    end,
  })
  server.route('/v1/metrics', {
    ack = '{}',
    handler = function(body)
      for _, pt in ipairs(otlp.metrics(decode(body))) do
        local d = vim.tbl_extend('force', events.slim_otel(pt.attrs), { value = pt.value })
        events.emit({ src = 'metric', sid = card_id(pt.attrs['session.id'] or pt.resource['session.id']), kind = pt.name, d = d })
      end
    end,
  })
  server.route('/v1/traces', { ack = '{}', handler = function() end })
  M.started = true
  for _, a in ipairs(require('up.agents').all()) do M.add_agent(a) end
  return server.port
end

-- Environment for a session we launch: the token, plus OpenTelemetry pointed
-- at our server (only this process tree; the user's own setup is untouched).
function M.env()
  M.start()
  return {
    UP_TOKEN = server.token,
    UP_URL = server.url(''), -- our server, for hook shims and static hook files
    OTEL_METRICS_EXPORTER = 'otlp',
    OTEL_LOGS_EXPORTER = 'otlp',
    OTEL_EXPORTER_OTLP_PROTOCOL = 'http/json',
    OTEL_EXPORTER_OTLP_ENDPOINT = server.url(''),
    OTEL_EXPORTER_OTLP_HEADERS = 'x-up-token=' .. server.token,
    OTEL_METRIC_EXPORT_INTERVAL = '2000',
    OTEL_LOGS_EXPORT_INTERVAL = '1000',
  }
end

-- A shell command for CLIs whose hooks can only run commands: POSTs the hook
-- JSON on stdin to /hook/<agent>, tagged with our session id (and the event
-- name, for CLIs whose payloads don't say which hook fired: it arrives as the
-- x-up-event header). Prints nothing and always exits 0, so it never blocks,
-- denies or fails anything. It only uses env vars every session gets
-- (UP_URL, UP_TOKEN, UP_SESSION), so the same text works in a static hook
-- file shipped with the app.
function M.hook_shim(agent, event)
  return string.format(
    [[curl -s --max-time 3 -H "x-up-token: $UP_TOKEN" -H "x-up-session: $UP_SESSION"%s --data-binary @- "$UP_URL/hook/%s" >/dev/null 2>&1 || true]],
    event and (' -H "x-up-event: ' .. event .. '"') or '', agent)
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
