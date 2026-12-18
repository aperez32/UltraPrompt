-- Cleans up after ourselves. Neovim stops its jobs when it exits, and a hard
-- kill hangs up their terminals, but anything that ignores SIGHUP survives:
-- an agent's tool subprocesses, MCP servers, background shells.
--
-- So each instance starts a small detached watchdog (tools/reaper.sh) that
-- records every process descended from Neovim once a second and, when Neovim
-- is gone (quit, crash, kill -9, closed terminal), ends whatever is left.
-- At startup we also sweep records left by instances whose watchdog died too.
-- Records live in stdpath('state')/procs/<nvim pid>.procs.

local uv = vim.uv
local M = {}

function M.dir()
  local d = vim.fn.stdpath('state') .. '/procs'
  vim.fn.mkdir(d, 'p')
  return d
end

function M.script() return require('up').root .. '/tools/reaper.sh' end

local function alive(pid)
  if not pid then return false end
  local ok, err = uv.kill(pid, 0)
  return ok == 0 or (err and err:find('EPERM')) ~= nil
end
M.alive = alive

local function spawn(args, on_exit)
  local stdout = uv.new_pipe(false)
  local out = {}
  local handle
  handle = uv.spawn('sh', { args = vim.list_extend({ M.script() }, args), stdio = { nil, stdout, nil }, detached = true }, function(code)
    handle:close()
    if on_exit then vim.schedule(function() on_exit(code, table.concat(out)) end) end
  end)
  if not handle then stdout:close(); return nil end
  stdout:read_start(function(_, data) if data then out[#out + 1] = data else stdout:close() end end)
  handle:unref() -- never keeps Neovim from exiting
  return handle
end

-- Reap records left by dead instances. cb(n processes ended) when done.
function M.sweep(cb)
  local me = uv.os_getpid()
  local pending, total = 0, 0
  for name, kind in vim.fs.dir(M.dir()) do
    local pid = tonumber(name:match('^(%d+)%.procs$'))
    if kind == 'file' and pid and pid ~= me and not alive(pid) then
      local path = M.dir() .. '/' .. name
      local f = io.open(path, 'r')
      local head = f and f:read('*l') or ''
      if f then f:close() end
      local dog = tonumber(head:match('^watchdog (%d+)'))
      if not alive(dog) then
        pending = pending + 1
        spawn({ 'reap', path }, function(_, out)
          total = total + (tonumber(out:match('%d+')) or 0)
          pending = pending - 1
          if pending == 0 and cb then cb(total) end
        end)
      end
    end
  end
  if pending == 0 and cb then cb(0) end
end

-- Start this instance's watchdog.
function M.watch()
  if M.handle then return M.handle end
  M.file = M.dir() .. '/' .. uv.os_getpid() .. '.procs'
  M.handle = spawn({ 'watch', tostring(uv.os_getpid()), M.file })
  return M.handle
end

-- Neovim runs as a UI process plus a server. If the terminal goes away (window
-- closed, tmux session killed) the UI dies but the server can keep running
-- headless, with every agent still inside it. So: when the last UI leaves
-- and none is back within a second, quit. Unsaved file edits are kept in
-- swap files (preserve, then exit without cleaning them up).
function M.exit_when_orphaned()
  vim.api.nvim_create_autocmd('UILeave', {
    callback = function()
      vim.defer_fn(function()
        if #vim.api.nvim_list_uis() > 0 then return end
        for _, b in ipairs(vim.api.nvim_list_bufs()) do
          if vim.bo[b].modified and vim.bo[b].buftype == '' then
            vim.cmd('silent! preserve')
            vim.api.nvim_exec_autocmds('VimLeavePre', {})
            os.exit(0)
          end
        end
        vim.cmd('qall!')
      end, 1000)
    end,
  })
end

function M.setup()
  if M._setup or vim.env.UP_NO_REAPER == '1' then return end
  M._setup = true
  M.exit_when_orphaned()
  M.sweep(function(n)
    if n > 0 then
      require('up.banner').toast(string.format('cleaned up %d leftover process%s from an earlier run', n, n == 1 and '' or 'es'), { kind = 'info', ms = 5000 })
    end
  end)
  M.watch()
end

return M
