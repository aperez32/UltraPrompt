-- Tiny local HTTP/1.1 server (127.0.0.1, random port) for telemetry:
-- Claude Code HTTP hooks, OTLP/HTTP-JSON exports, and status-line requests.
--
-- Every request must carry the per-run secret in `x-up-token`. Requests are
-- answered right away from the libuv callback (hooks get an empty 200, which
-- Claude Code treats as "no decision"), and the payload is handed to the
-- route's handler on the main loop. Routes registered with `reply = true`
-- are answered by the handler instead (used for the status line).

local uv = vim.uv
local M = { routes = {}, port = nil, token = nil, stats = { requests = 0, rejected = 0, bad = 0 } }

local function respond(client, status, body, ctype)
  if client:is_closing() then return end
  body = body or ''
  local reason = ({ [200] = 'OK', [400] = 'Bad Request', [401] = 'Unauthorized', [404] = 'Not Found' })[status] or 'OK'
  client:write(table.concat({
    'HTTP/1.1 ', status, ' ', reason, '\r\n',
    'Content-Type: ', ctype or 'application/json', '\r\n',
    'Content-Length: ', #body, '\r\n',
    'Connection: keep-alive\r\n\r\n', body,
  }))
end

-- route: fn(path) -> { handler = fn(body, req), reply = bool, ack = '{}' }
function M.route(path, spec) M.routes[path] = spec end

local function dechunk(body)
  local out, i = {}, 1
  while true do
    local line_end = body:find('\r\n', i, true)
    if not line_end then return nil end
    local size = tonumber(body:sub(i, line_end - 1):match('^%x+'), 16)
    if not size then return nil end
    if size == 0 then return table.concat(out), line_end + 4 end
    local chunk_start = line_end + 2
    if #body < chunk_start + size + 1 then return nil end
    out[#out + 1] = body:sub(chunk_start, chunk_start + size - 1)
    i = chunk_start + size + 2
  end
end

-- Parse as many complete requests as `buf` holds. Returns requests, rest.
local function parse(buf)
  local reqs = {}
  while true do
    local head_end = buf:find('\r\n\r\n', 1, true)
    if not head_end then break end
    local head = buf:sub(1, head_end - 1)
    local method, path = head:match('^(%u+) (%S+) HTTP/1%.%d')
    local headers = {}
    for k, v in head:gmatch('\r\n([^:\r\n]+):%s*([^\r\n]*)') do headers[k:lower()] = v end
    local body_start = head_end + 4
    local body, consumed
    if (headers['transfer-encoding'] or ''):lower():find('chunked') then
      local b, used = dechunk(buf:sub(body_start))
      if not b then break end
      body, consumed = b, body_start + used - 1
    else
      local len = tonumber(headers['content-length'] or '0') or 0
      if #buf < body_start + len - 1 then break end
      body, consumed = buf:sub(body_start, body_start + len - 1), body_start + len - 1
    end
    reqs[#reqs + 1] = { method = method, path = (path or ''):gsub('%?.*', ''), headers = headers, body = body }
    buf = buf:sub(consumed + 1)
  end
  return reqs, buf
end

function M.start()
  if M.server then return M.port end
  M.token = M.token or string.format('%08x%08x', math.random(0, 0x7fffffff), uv.hrtime() % 0x7fffffff)
  local server = uv.new_tcp()
  assert(server:bind('127.0.0.1', 0))
  server:listen(128, function(err)
    if err then return end
    local client = uv.new_tcp()
    server:accept(client)
    local buf = ''
    client:read_start(function(rerr, chunk)
      if rerr or not chunk then
        if not client:is_closing() then client:close() end
        return
      end
      buf = buf .. chunk
      local reqs
      reqs, buf = parse(buf)
      for _, req in ipairs(reqs) do
        M.stats.requests = M.stats.requests + 1
        local spec = M.routes[req.path]
        if req.headers['x-up-token'] ~= M.token then
          M.stats.rejected = M.stats.rejected + 1
          respond(client, 401, '')
        elseif not spec or req.method ~= 'POST' then
          respond(client, 404, '')
        elseif spec.reply then
          vim.schedule(function()
            local ok, out = pcall(spec.handler, req.body, req)
            respond(client, 200, ok and tostring(out or '') or '', 'text/plain')
          end)
        else
          respond(client, 200, spec.ack or '')
          vim.schedule(function()
            local ok, e = pcall(spec.handler, req.body, req)
            if not ok then M.stats.bad = M.stats.bad + 1; M.last_error = e end
          end)
        end
      end
    end)
  end)
  M.server = server
  M.port = server:getsockname().port
  return M.port
end

function M.url(path) return string.format('http://127.0.0.1:%d%s', M.start(), path or '') end

return M
