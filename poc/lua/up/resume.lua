-- Resume an existing Claude Code session inside ULTRAPROMPT (`claude --resume`),
-- with our hooks, telemetry and sidebar card like any session we start.
--
-- Sessions are the transcripts Claude keeps in ~/.claude/projects/<dir>/<id>.jsonl.
-- For the picker we read only the head of each file (its cwd and first prompt)
-- and its tail (the latest title Claude gave it), so big transcripts stay cheap.
-- Nothing leaves the machine.

local uv = vim.uv
local M = {}

function M.root() return (vim.env.CLAUDE_CONFIG_DIR or (vim.env.HOME .. '/.claude')) .. '/projects' end

local function decode(line)
  local ok, d = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
  return ok and type(d) == 'table' and d or nil
end

local function text_of(content)
  if type(content) == 'string' then return content end
  if type(content) == 'table' then
    for _, b in ipairs(content) do
      if type(b) == 'table' and b.type == 'text' and type(b.text) == 'string' then return b.text end
    end
  end
  return nil
end

-- { id, path, mtime, cwd, title, first } for one transcript
function M.read(path)
  local st = uv.fs_stat(path)
  if not st then return nil end
  local info = { id = vim.fn.fnamemodify(path, ':t:r'), path = path, mtime = st.mtime.sec, size = st.size }
  local f = io.open(path, 'r')
  if not f then return nil end
  local n = 0
  for line in f:lines() do
    n = n + 1
    if n > 200 or (info.cwd and info.first) then break end
    local d = decode(line)
    if d then
      info.cwd = info.cwd or d.cwd
      if d.type == 'user' and not info.first and not d.isMeta and type(d.message) == 'table' then
        local t = text_of(d.message.content)
        -- skip command wrappers and system reminders
        if t and not t:match('^%s*<') then info.first = vim.trim(t:gsub('%s+', ' ')) end
      end
    end
  end
  -- the latest title is near the end
  f:seek('end', -math.min(info.size, 262144))
  local tail = f:read('*a') or ''
  f:close()
  for line in tail:gmatch('[^\n]+') do
    if line:find('"type":"custom%-title"') or line:find('"type":"ai%-title"') then
      local d = decode(line)
      if d then info.title = d.customTitle or d.aiTitle or d.title or info.title end
    end
  end
  return info
end

-- Recent sessions, newest first. opts: { limit = 20, cwd (only this project) }
function M.list(opts)
  opts = opts or {}
  local all = {}
  for dir, kind in vim.fs.dir(M.root()) do
    if kind == 'directory' then
      for name, k in vim.fs.dir(M.root() .. '/' .. dir) do
        if k == 'file' and name:match('^%x+%-%x+%-%x+%-%x+%-%x+%.jsonl$') then
          local p = M.root() .. '/' .. dir .. '/' .. name
          local st = uv.fs_stat(p)
          if st then all[#all + 1] = { path = p, mtime = st.mtime.sec } end
        end
      end
    end
  end
  table.sort(all, function(a, b) return a.mtime > b.mtime end)
  local out = {}
  for _, x in ipairs(all) do
    local info = M.read(x.path)
    if info and info.cwd and (not opts.cwd or info.cwd == opts.cwd) then out[#out + 1] = info end
    if #out >= (opts.limit or 20) then break end
  end
  return out
end

local function ago(sec)
  local d = os.time() - sec
  if d < 90 then return 'just now' end
  if d < 3600 then return math.floor(d / 60) .. 'm ago' end
  if d < 86400 then return math.floor(d / 3600) .. 'h ago' end
  return math.floor(d / 86400) .. 'd ago'
end

function M.label(info)
  local what = info.title or info.first or '(no prompt yet)'
  if vim.fn.strchars(what) > 70 then what = vim.fn.strcharpart(what, 0, 69) .. '…' end
  return string.format('%-9s %-16s %s', ago(info.mtime), vim.fn.fnamemodify(info.cwd, ':t'), what)
end

-- Is some other claude process already running this session? (two writers
-- on one transcript would interleave). Best effort: a claude command line
-- launching this id (`--resume <id>` / `--session-id <id>`). A session
-- started as plain `claude` can't be told apart this way.
function M.in_use(id)
  local r = vim.system({ 'ps', '-A', '-o', 'command=' }, { text = true }):wait(2000)
  for line in ((r and r.stdout) or ''):gmatch('[^\n]+') do
    -- a claude process with this id; not ULTRAPROMPT's own launcher or Neovim,
    -- whose command lines can carry the id too (`ultraprompt --resume <id>`)
    local launched = line:find('--resume ' .. id, 1, true) or line:find('--session-id ' .. id, 1, true) or line:find('-r ' .. id, 1, true)
    if launched and line:find('%f[%w]claude%f[%W]') and not line:find('ultraprompt', 1, true)
      and not line:find('nvim', 1, true) and not line:find('sh -c', 1, true) then
      return true
    end
  end
  return false
end

-- Open a session in ULTRAPROMPT.
function M.open(info)
  local sessions = require('up.sessions')
  if sessions.by_id[info.id] then
    sessions.switch(sessions.index(sessions.by_id[info.id]))
    return sessions.by_id[info.id]
  end
  if M.in_use(info.id) then
    vim.notify('ultraprompt: that session is still open in another claude process; close it there first', vim.log.levels.ERROR)
    return nil
  end
  if not info.cwd or not uv.fs_stat(info.cwd) then
    vim.notify('ultraprompt: the project folder for this session is gone: ' .. tostring(info.cwd), vim.log.levels.ERROR)
    return nil
  end
  local name = info.title or vim.fn.fnamemodify(info.cwd, ':t')
  if vim.fn.strchars(name) > 24 then name = vim.fn.strcharpart(name, 0, 23) .. '…' end
  sessions.open_sidebar()
  return sessions.new({ resume = info.id, cwd = info.cwd, name = name })
end

-- The transcript of a session id, or nil. A session that never got a prompt
-- has none, and `claude --resume` can't bring it back.
function M.find(id)
  for dir, kind in vim.fs.dir(M.root()) do
    local p = M.root() .. '/' .. dir .. '/' .. id .. '.jsonl'
    if kind == 'directory' and uv.fs_stat(p) then return p end
  end
  return nil
end

-- :UpResume [id|last]
function M.command(arg)
  arg = vim.trim(arg or '')
  if arg ~= '' and arg ~= 'last' then
    local found
    for dir, kind in vim.fs.dir(M.root()) do
      if kind == 'directory' and uv.fs_stat(M.root() .. '/' .. dir .. '/' .. arg .. '.jsonl') then
        found = M.read(M.root() .. '/' .. dir .. '/' .. arg .. '.jsonl')
      end
    end
    if not found then vim.notify('ultraprompt: no Claude session ' .. arg, vim.log.levels.ERROR) return end
    return M.open(found)
  end
  local list = M.list({ limit = 20 })
  if #list == 0 then vim.notify('ultraprompt: no Claude sessions found in ' .. M.root(), vim.log.levels.WARN) return end
  if arg == 'last' then return M.open(list[1]) end
  vim.ui.select(list, { prompt = 'Resume which Claude session?', format_item = M.label }, function(choice)
    if choice then M.open(choice) end
  end)
end

return M
