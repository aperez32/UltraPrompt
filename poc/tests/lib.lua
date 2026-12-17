-- Minimal async test harness for headless Neovim.
--
-- Tests run inside a coroutine and wait by yielding back to Neovim's main
-- loop, so typed keys, mode changes and scheduled callbacks are processed
-- exactly as in real use (vim.wait() inside a script does not do that).
local M = { results = {} }

function M.out(s) io.stdout:write(s .. '\n'); io.stdout:flush() end

local co
local function resume_later(ms)
  vim.defer_fn(function()
    local ok, err = coroutine.resume(co)
    if not ok then M.out('HARNESS ERROR ' .. tostring(err)); vim.cmd('cquit 2') end
  end, ms)
end

function M.sleep(ms)
  resume_later(ms)
  coroutine.yield()
end

function M.wait(ms, cond, what)
  local deadline = vim.uv.now() + ms
  while true do
    local ok, v = pcall(cond)
    if ok and v then return v end
    if vim.uv.now() >= deadline then error('timed out waiting for ' .. (what or 'condition'), 2) end
    M.sleep(10)
  end
end

function M.test(name, fn)
  -- UP_ONLY=<text>[,<text>...]: run only the tests whose name contains one of them
  if vim.env.UP_ONLY then
    local hit = false
    for want in vim.gsplit(vim.env.UP_ONLY, ',', { plain = true }) do
      if want ~= '' and name:find(want, 1, true) then hit = true end
    end
    if not hit then return end
  end
  local t0 = vim.uv.hrtime()
  local ok, err = xpcall(fn, debug.traceback)
  local ms = (vim.uv.hrtime() - t0) / 1e6
  M.out(string.format('%s %s (%.0fms)', ok and 'PASS' or 'FAIL', name, ms))
  if not ok then M.out('     ' .. tostring(err):gsub('\n', '\n     ')) end
  table.insert(M.results, ok)
end

function M.note(fmt, ...) M.out('     · ' .. string.format(fmt, ...)) end

function M.eq(a, b, what)
  if a ~= b then error(string.format('%s: expected %s, got %s', what or 'value', vim.inspect(b), vim.inspect(a)), 2) end
end

function M.run(body)
  co = coroutine.create(function()
    body()
    local pass = 0
    for _, r in ipairs(M.results) do if r then pass = pass + 1 end end
    M.out(string.format('\n%d/%d passed', pass, #M.results))
    vim.schedule(function() vim.cmd(pass == #M.results and 'qa!' or 'cquit 1') end)
  end)
  resume_later(0)
end

function M.lines(buf) return vim.api.nvim_buf_get_lines(buf, 0, -1, false) end

-- Run a shell command; returns { code, stdout } without blocking the loop.
function M.sh(script, env)
  local res
  vim.system({ 'sh', '-c', script }, { env = env, text = true }, function(r) res = r end)
  M.wait(10000, function() return res end, 'sh: ' .. script)
  return res
end

return M
