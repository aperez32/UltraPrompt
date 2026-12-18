-- New versions: once a day, a quick look at which release is the latest
-- (github.com/<repo>/releases/latest redirects to its tag: one HEAD-sized
-- request, nothing about you in it). When it's newer than the one running, a
-- toast says so; `ultraprompt update` installs it. Only for installed
-- releases (a source checkout has no VERSION file: git pull is its update).
-- UP_NO_UPDATE_CHECK=1 turns the check off.

local uv = vim.uv
local M = {}
M.REPO = 'aperez32/UltraPrompt'
M.EVERY = 24 * 3600 -- seconds between checks

-- The running version (installed releases have a VERSION file), or nil.
function M.current()
  local f = io.open(require('up').root .. '/VERSION', 'r')
  if not f then return nil end
  local v = vim.trim(f:read('*a') or '')
  f:close()
  return v ~= '' and v or nil
end

-- 'v0.1.10' -> { 0, 1, 10 }; nil if it isn't vX.Y.Z
function M.parse(v)
  local a, b, c = tostring(v or ''):match('^v?(%d+)%.(%d+)%.(%d+)')
  return a and { tonumber(a), tonumber(b), tonumber(c) } or nil
end

-- Is version a newer than b?
function M.newer(a, b)
  local x, y = M.parse(a), M.parse(b)
  if not x or not y then return false end
  for i = 1, 3 do
    if x[i] ~= y[i] then return x[i] > y[i] end
  end
  return false
end

local function state_file() return vim.fn.stdpath('state') .. '/update.json' end
local function load()
  local f = io.open(state_file(), 'r')
  if not f then return {} end
  local ok, d = pcall(vim.json.decode, f:read('*a'))
  f:close()
  return ok and type(d) == 'table' and d or {}
end
local function save(d)
  local f = io.open(state_file(), 'w')
  if f then f:write(vim.json.encode(d)); f:close() end
end

-- cb(tag or nil): the latest release's tag, from where /releases/latest redirects.
function M.fetch_latest(cb)
  local url = 'https://github.com/' .. M.REPO .. '/releases/latest'
  local ok = pcall(vim.system, { 'curl', '-s', '-o', '/dev/null', '--max-time', '5', '-w', '%{redirect_url}', url },
    { text = true }, vim.schedule_wrap(function(r)
      cb(r.code == 0 and (r.stdout or ''):match('/tag/(v[%d%.]+)$') or nil)
    end))
  if not ok then cb(nil) end
end

-- Toast when `latest` is newer than what's running.
function M.announce(latest, current)
  current = current or M.current()
  if not (latest and current and M.newer(latest, current)) then return false end
  require('up.banner').toast(string.format('ULTRAPROMPT %s is out (you have %s) · run `ultraprompt update`', latest, current),
    { kind = 'info', ms = 9000 })
  return true
end

-- At most once a day: look, remember, announce. opts.force skips the day limit.
function M.check(opts)
  opts = opts or {}
  if vim.env.UP_NO_UPDATE_CHECK == '1' then return end
  local current = M.current()
  if not current then return end -- a source checkout
  local st = load()
  if not opts.force and st.checked_at and os.time() - st.checked_at < M.EVERY then return end
  M.fetch_latest(function(tag)
    st.checked_at = os.time()
    if tag then st.latest = tag end
    save(st)
    M.announce(tag, current)
  end)
end

return M
