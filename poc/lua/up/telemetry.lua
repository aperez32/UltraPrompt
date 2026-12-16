-- Telemetry from Claude Code hooks.
--
-- Neovim listens on a unix socket. Each Claude process is launched with
-- `--settings` adding hooks whose command is `nc -U $UP_SOCK`: the hook's JSON
-- (stdin) goes straight to us. Claude's status line command uses the same
-- socket, and whatever we reply is shown as Claude's status line.

local uv = vim.uv
local M = { handlers = {}, log = {}, sock = nil }

M.EVENTS = { 'SessionStart', 'UserPromptSubmit', 'PreToolUse', 'PostToolUse', 'Stop', 'SubagentStop', 'Notification', 'SessionEnd' }
local TOOL_EVENTS = { PreToolUse = true, PostToolUse = true }

-- Register fn(msg) for an event name ('*' for all, 'StatusLine' for status
-- line requests; a StatusLine handler may return the status text).
function M.on(event, fn)
  M.handlers[event] = M.handlers[event] or {}
  table.insert(M.handlers[event], fn)
end

function M.dispatch(msg)
  local event = msg.hook_event_name or 'StatusLine'
  local entry = { t = uv.hrtime(), event = event, msg = msg }
  table.insert(M.log, entry)
  if #M.log > 500 then table.remove(M.log, 1) end
  local reply
  for _, key in ipairs({ event, '*' }) do
    for _, fn in ipairs(M.handlers[key] or {}) do
      local ok, r = pcall(fn, msg, event)
      if ok and r ~= nil and reply == nil then reply = r end
      if not ok then vim.notify('ultraprompt telemetry handler: ' .. tostring(r), vim.log.levels.WARN) end
    end
  end
  return reply
end

function M.start()
  if M.server then return M.sock end
  M.sock = vim.fn.stdpath('run') .. '/ultraprompt-' .. vim.fn.getpid() .. '.sock'
  os.remove(M.sock)
  local server = uv.new_pipe(false)
  assert(server:bind(M.sock))
  server:listen(64, function(err)
    if err then return end
    local client = uv.new_pipe(false)
    server:accept(client)
    local buf, done = '', false
    local function finish(msg)
      done = true
      client:read_stop()
      vim.schedule(function()
        local reply = M.dispatch(msg)
        if reply and not client:is_closing() then
          client:write(tostring(reply), function() if not client:is_closing() then client:close() end end)
        elseif not client:is_closing() then
          client:close()
        end
      end)
    end
    client:read_start(function(rerr, chunk)
      if done then return end
      if rerr or not chunk then
        local ok, msg = pcall(vim.json.decode, buf)
        if ok and type(msg) == 'table' then return finish(msg) end
        if not client:is_closing() then client:close() end
        return
      end
      buf = buf .. chunk
      -- Each payload is one JSON object; handle it as soon as it parses.
      local ok, msg = pcall(vim.json.decode, buf)
      if ok and type(msg) == 'table' then finish(msg) end
    end)
  end)
  M.server = server
  vim.api.nvim_create_autocmd('VimLeavePre', { callback = function() os.remove(M.sock) end })
  return M.sock
end

local HOOK_CMD = 'nc -U -w 3 "$UP_SOCK" >/dev/null 2>&1 || true'
local STATUS_CMD = 'nc -U -w 3 "$UP_SOCK" 2>/dev/null || true'

-- JSON for `claude --settings`.
function M.settings()
  local hooks = {}
  for _, ev in ipairs(M.EVENTS) do
    local entry = { hooks = { { type = 'command', command = HOOK_CMD, timeout = 5 } } }
    if TOOL_EVENTS[ev] then entry.matcher = '*' end
    hooks[ev] = { entry }
  end
  return vim.json.encode({
    hooks = hooks,
    statusLine = { type = 'command', command = STATUS_CMD, padding = 0 },
  })
end

-- Lines added/removed from a PostToolUse payload (Edit/Write/MultiEdit).
function M.diff_size(msg)
  local res = msg.tool_response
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
