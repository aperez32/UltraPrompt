-- Agents (harnesses): the coding-agent CLIs ULTRAPROMPT runs in its terminals.
--
-- Everything that depends on one particular CLI lives in its adapter
-- (lua/up/agents/<name>.lua), so the rest of the app (sessions, telemetry,
-- stats, the game layer) never asks "is this Claude Code?".
--
-- An adapter is a table:
--
--   name       'claude': saved in the workspace, the key for :UpNew <name>
--   label      'Claude Code': for people
--   bin        the executable, e.g. 'claude'
--   command(s, opts) -> argv
--              starts the CLI for session s = { id, cwd, resume (bool) }.
--              opts.bin / opts.args come from the caller (tests, :UpNew)
--   env(s) -> table
--              extra environment for this session only: where to send hooks
--              and OpenTelemetry. The user's own config is never touched.
--   probe()    optional: learn things about the installed CLI in the background
--              (e.g. its version, to know which hook events it has)
--   normalize(payload, req) -> { event, ... }
--              optional: hooks this CLI POSTs to /hook/<name> become events on
--              the bus. Events use Claude Code's hook vocabulary (kind =
--              'PreToolUse', d.tool_name = 'Bash', ...), the de facto standard
--              most CLIs copy, so up.stats and the game layer work unchanged.
--              The session is our id, sent by the hook shim as `x-up-session`
--              (from $UP_SESSION), since most CLIs pick their own ids.
--   store      optional: the CLI's own saved sessions, for :UpResume and for
--              bringing sessions back after a restart / Alt-c:
--                list(opts) -> { info }   newest first; info = { id, cwd, mtime, title, first }
--                find(id) -> path|nil     is there anything to resume?
--                in_use(id) -> bool       is another process running it?
--
-- Claude Code chooses neither: we pick its session id (`--session-id`) and its
-- hooks POST to /hook with that id inside, so it needs no normalize().

local M = { order = {}, by_name = {} }
M.DEFAULT = 'claude'

function M.register(a)
  assert(a.name and a.command, 'an agent needs a name and a command')
  a.label = a.label or a.name
  a.bin = a.bin or a.name
  if not M.by_name[a.name] then M.order[#M.order + 1] = a.name end
  M.by_name[a.name] = a
  -- the server may be up already: listen for its hooks too
  local tel = package.loaded['up.telemetry']
  if tel then tel.add_agent(a) end
  return a
end

-- The adapter by name (nil: the default one). Unknown names -> nil.
function M.get(name)
  return M.by_name[name or M.DEFAULT]
end

-- The adapter running session s (nil for plain programs: fake agents, tests).
function M.of(s)
  return s and s.agent and M.by_name[s.agent] or nil
end

-- Is its executable on PATH?
function M.available(a)
  if type(a) == 'string' then a = M.get(a) end
  if not a then return false end
  if a.available then return a.available() end
  return vim.fn.executable(a.bin) == 1
end

-- Adapters in registration order.
function M.all()
  local out = {}
  for _, n in ipairs(M.order) do out[#out + 1] = M.by_name[n] end
  return out
end

-- Adapters that keep sessions we can resume.
function M.with_store()
  return vim.tbl_filter(function(a) return a.store ~= nil end, M.all())
end

-- Built-in adapters, in picker order. Ones whose module isn't there (yet)
-- are skipped.
for _, name in ipairs({ 'claude', 'copilot', 'codex', 'cursor', 'antigravity' }) do
  local ok, a = pcall(require, 'up.agents.' .. name)
  if ok then M.register(a)
  elseif not tostring(a):find("module 'up.agents." .. name .. "' not found", 1, true) then
    vim.notify('ultraprompt: agent ' .. name .. ' failed to load: ' .. tostring(a), vim.log.levels.WARN)
  end
end

return M
