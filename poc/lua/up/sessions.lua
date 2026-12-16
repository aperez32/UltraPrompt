-- Sessions: each one is the real interactive `claude` in a terminal buffer,
-- shown in the main window, with a sidebar listing them all.

local telemetry = require('up.telemetry')
local api = vim.api
local M = { list = {}, cur = 0, by_id = {} }

M.INHERITED = {
  'CLAUDECODE', 'CLAUDE_PID', 'CLAUDE_EFFORT', 'CLAUDE_CODE_ENTRYPOINT', 'CLAUDE_CODE_EXECPATH',
  'CLAUDE_CODE_SESSION_ID', 'CLAUDE_CODE_CHILD_SESSION', 'CLAUDE_CODE_SESSION_ATTENDED',
  'CLAUDE_CODE_MESSAGING_SOCKET', 'CLAUDE_CODE_MESSAGING_TOKEN', 'CLAUDE_CODE_CHILD_NOTES_DIR',
}

local SPIN ={ '⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏' }

api.nvim_set_hl(0, 'UpSidebarHead', { fg = '#000000', bg = '#00e5ff', bold = true, default = true })
api.nvim_set_hl(0, 'UpSidebarCur', { fg = '#ff33cc', bold = true, default = true })

local function uuid()
  local b = {}
  for i = 1, 16 do b[i] = math.random(0, 255) end
  b[7] = b[7] % 16 + 64  -- version 4
  b[9] = b[9] % 64 + 128 -- variant
  local h = {}
  for i = 1, 16 do h[i] = string.format('%02x', b[i]) end
  local s = table.concat(h)
  return s:sub(1, 8) .. '-' .. s:sub(9, 12) .. '-' .. s:sub(13, 16) .. '-' .. s:sub(17, 20) .. '-' .. s:sub(21, 32)
end
M.uuid = uuid

-- ---- windows ----------------------------------------------------------------

function M.sidebar_open() return M.side_win and api.nvim_win_is_valid(M.side_win) end

function M.main_win()
  if M.main and api.nvim_win_is_valid(M.main) then return M.main end
  for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
    if w ~= M.side_win and api.nvim_win_get_config(w).relative == '' then M.main = w; return w end
  end
  M.main = api.nvim_get_current_win()
  return M.main
end

function M.open_sidebar()
  if M.sidebar_open() then return end
  local main = M.main_win()
  M.side_buf = M.side_buf and api.nvim_buf_is_valid(M.side_buf) and M.side_buf or api.nvim_create_buf(false, true)
  M.side_win = api.nvim_open_win(M.side_buf, false, { split = 'left', win = main, width = 26 })
  for k, v in pairs({ number = false, relativenumber = false, signcolumn = 'no', winfixwidth = true, cursorline = false, wrap = false }) do
    vim.wo[M.side_win][k] = v
  end
  M.render()
end

local spin = 0
function M.render()
  if not M.sidebar_open() then return end
  spin = spin + 1
  local lines = { ' SESSIONS', '' }
  for i, s in ipairs(M.list) do
    local st = s.status == 'busy' and SPIN[spin % #SPIN + 1] or s.status == 'waiting' and '!' or s.status == 'exited' and '×' or '·'
    lines[#lines + 1] = string.format('%s%d %s %s', i == M.cur and '▌' or ' ', i, st, s.name)
  end
  vim.bo[M.side_buf].modifiable = true
  api.nvim_buf_set_lines(M.side_buf, 0, -1, false, lines)
  vim.bo[M.side_buf].modifiable = false
  local ns = api.nvim_create_namespace('up.sidebar')
  api.nvim_buf_clear_namespace(M.side_buf, ns, 0, -1)
  api.nvim_buf_set_extmark(M.side_buf, ns, 0, 0, { line_hl_group = 'UpSidebarHead' })
  if M.cur > 0 then api.nvim_buf_set_extmark(M.side_buf, ns, M.cur + 1, 0, { line_hl_group = 'UpSidebarCur' }) end
end

-- ---- sessions ---------------------------------------------------------------

-- opts: { cwd, name, args (extra claude args), cmd (override the whole
-- command, e.g. a fake program in tests), env }
function M.new(opts)
  opts = opts or {}
  local sock = telemetry.start()
  local id = uuid()
  local cwd = opts.cwd or vim.fn.getcwd()
  local cmd = opts.cmd
  if not cmd then
    cmd = { opts.bin or 'claude', '--session-id', id, '--settings', telemetry.settings() }
    vim.list_extend(cmd, opts.args or {})
    -- If ULTRAPROMPT itself was started from inside a Claude Code session,
    -- don't let that session's markers leak into ours (they turn off
    -- transcript saving and hand out its messaging socket).
    local unset = {}
    for _, k in ipairs(M.INHERITED) do
      if vim.env[k] then vim.list_extend(unset, { '-u', k }) end
    end
    if #unset > 0 then cmd = vim.list_extend(vim.list_extend({ 'env' }, unset), cmd) end
  end
  local env = vim.tbl_extend('force', { UP_SOCK = sock, UP_SESSION = id }, opts.env or {})
  local ide = M.ide_env and M.ide_env() or nil
  if ide then env = vim.tbl_extend('keep', env, ide) end

  local buf = api.nvim_create_buf(true, false)
  local win = M.main_win()
  api.nvim_win_set_buf(win, buf)
  local s = { id = id, buf = buf, cwd = cwd, status = 'idle', name = opts.name or vim.fn.fnamemodify(cwd, ':t'), events = {} }
  api.nvim_win_call(win, function()
    s.job = vim.fn.jobstart(cmd, {
      term = true, cwd = cwd, env = env,
      on_exit = function(_, code)
        s.status = 'exited'
        s.exit_code = code
        M.render()
      end,
    })
  end)
  vim.b[buf].up_session = id
  table.insert(M.list, s)
  M.by_id[id] = s
  M.cur = #M.list
  M.render()
  return s
end

function M.current() return M.list[M.cur] end

function M.switch(i)
  local s = M.list[i]
  if not s then return end
  local insert = api.nvim_get_mode().mode == 't'
  M.cur = i
  local win = M.main_win()
  api.nvim_win_set_buf(win, s.buf)
  if api.nvim_get_current_win() ~= win then api.nvim_set_current_win(win) end
  if insert then vim.cmd.startinsert() end
  M.render()
end

function M.next() if #M.list > 0 then M.switch(M.cur % #M.list + 1) end end
function M.prev() if #M.list > 0 then M.switch((M.cur - 2) % #M.list + 1) end end

-- Text currently visible in a session's terminal.
function M.screen(s)
  return table.concat(api.nvim_buf_get_lines(s.buf, 0, -1, false), '\n')
end

-- Type into a session as if from the keyboard (goes through Neovim's key
-- encoding, so <S-CR> etc. reach the program the way real keys do).
function M.send_keys(s, keys)
  M.switch(M.index(s))
  api.nvim_input((api.nvim_get_mode().mode == 't' and '' or 'i') .. keys)
end

function M.index(s)
  for i, x in ipairs(M.list) do if x == s then return i end end
end

function M.close_all()
  for _, s in ipairs(M.list) do pcall(vim.fn.jobstop, s.job) end
end

-- Status from hooks.
telemetry.on('*', function(msg, event)
  local s = msg.session_id and M.by_id[msg.session_id]
  if not s then return end
  table.insert(s.events, event)
  if event == 'UserPromptSubmit' or event == 'PreToolUse' then s.status = 'busy'
  elseif event == 'Stop' then s.status = 'idle'
  elseif event == 'Notification' then s.status = 'waiting' end
  M.render()
end)

return M
