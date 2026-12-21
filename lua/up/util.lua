-- Small helpers shared by many modules: files, JSON, text, colors. Anything
-- here is plain Lua or a thin wrapper, with no state and no other up.* module.

local M = {}

-- ---- files and JSON ---------------------------------------------------------

function M.read_file(path)
  local f = io.open(path, 'r')
  if not f then return nil end
  local text = f:read('*a')
  f:close()
  return text
end

-- Written next to the target, then moved over it: a crash or a full disk
-- mid-write leaves the old file, never half of the new one. Creates the folder
-- if needed. -> true when saved
function M.write_file(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  local tmp = string.format('%s.%d.tmp', path, vim.uv.os_getpid())
  local f = io.open(tmp, 'w')
  if not f then return false end
  local ok = f:write(text)
  ok = f:close() and ok
  if ok and os.rename(tmp, path) then return true end
  os.remove(tmp)
  return false
end

-- A JSON object or list as a table, with `null` as nil (vim.NIL is truthy);
-- nil when it isn't one.
function M.decode(text)
  if type(text) ~= 'string' then return nil end
  local ok, d = pcall(vim.json.decode, text, { luanil = { object = true, array = true } })
  return ok and type(d) == 'table' and d or nil
end

function M.read_json(path) return M.decode(M.read_file(path)) end
function M.write_json(path, data) return M.write_file(path, vim.json.encode(data)) end

-- ---- text -------------------------------------------------------------------

-- 1234567 -> '1,234,567'
function M.commas(x)
  local s = tostring(math.floor(x))
  while true do
    local k
    s, k = s:gsub('^(-?%d+)(%d%d%d)', '%1,%2')
    if k == 0 then return s end
  end
end

-- 1234567 -> '1.2M', 12345 -> '12.3k', 123 -> '123'
function M.short(x)
  x = x or 0
  if x >= 1e6 then return string.format('%.1fM', x / 1e6) end
  if x >= 1e4 then return string.format('%.1fk', x / 1e3) end
  return tostring(math.floor(x + 0.5))
end

-- Word wrap to lines of at most w bytes (longer words keep their own line).
function M.wrap(text, w)
  local lines, cur = {}, ''
  for word in text:gmatch('%S+') do
    if #cur + #word + 1 > w then lines[#lines + 1] = cur; cur = word
    else cur = cur == '' and word or (cur .. ' ' .. word) end
  end
  if cur ~= '' then lines[#lines + 1] = cur end
  return lines
end

-- The lines of a text; a final newline doesn't add an empty one.
function M.lines_of(s)
  local out = {}
  if type(s) ~= 'string' or s == '' then return out end
  for l in (s:sub(-1) == '\n' and s or s .. '\n'):gmatch('([^\n]*)\n') do out[#out + 1] = l end
  return out
end

function M.pick(t) return t[math.random(#t)] end

-- ---- colors -----------------------------------------------------------------

-- Define a module's highlight groups now, and again after a colorscheme
-- change (which clears them). fn(set) calls set(group, opts).
function M.highlights(fn)
  local function set(name, opts) vim.api.nvim_set_hl(0, name, opts) end
  fn(set)
  vim.api.nvim_create_autocmd('ColorScheme', { callback = function() fn(set) end })
end

return M
