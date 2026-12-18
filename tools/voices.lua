-- Render every fixed voice line ahead of time (the release build runs this):
--
--   nvim -l tools/voices.lua <repo root> <out dir>
--
-- For each line in sound.voice_catalog(): `say` in its voice and rate, or
-- tools/voice_fx.py for an effect (the Elder Spiral), then AAC through
-- macOS's afconvert, saved as <out dir>/<sound.voice_key>.m4a. At runtime
-- sound.say plays these instead of speaking live. A line that can't be
-- rendered (a voice missing on this Mac) is skipped: it is spoken live then.
-- With UP_VOICES_STRICT=1 (the release build) any skipped line fails the run.

local root, out = arg[1], arg[2]
assert(root and out, 'usage: nvim -l tools/voices.lua <repo root> <out dir>')
vim.opt.rtp:prepend(root)
vim.fn.mkdir(out, 'p')

local sound = require('up.sound')
local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, 'p')
local python = root .. '/.deps/pyenv/bin/python'

local function run(cmd)
  local r = vim.system(cmd, { text = true }):wait(60000)
  return r.code == 0, vim.trim((r.stderr or '') .. (r.stdout or ''))
end

local made, skipped = 0, {}
for i, line in ipairs(sound.voice_catalog()) do
  local o = line.opts
  local dest = out .. '/' .. sound.voice_key(line.text, o) .. '.m4a'
  local raw = string.format('%s/%d.%s', tmp, i, o.fx and 'wav' or 'aiff')
  local ok, err
  if o.fx then
    ok, err = run({ python, '-I', root .. '/tools/voice_fx.py', o.fx, o.voice or sound.voice, tostring(o.rate or 175),
      tostring(o.fx_slow or 0.88), raw, line.text })
  else
    local cmd = { 'say', '-v', o.voice or sound.voice, '-o', raw }
    if o.rate then vim.list_extend(cmd, { '-r', tostring(o.rate) }) end
    cmd[#cmd + 1] = line.text
    ok, err = run(cmd)
  end
  if ok then ok, err = run({ 'afconvert', '-f', 'm4af', '-d', 'aac', '-b', '64000', raw, dest }) end
  if ok then made = made + 1 else skipped[#skipped + 1] = line.text:sub(1, 50) .. ': ' .. err:sub(1, 120) end
end
vim.fn.delete(tmp, 'rf')
io.write(string.format('voices: %d rendered into %s\n', made, out))
for _, s in ipairs(skipped) do io.write('  skipped ' .. s .. '\n') end
-- a release must not ship with voices missing (UP_VOICES_STRICT=1 in CI)
if vim.env.UP_VOICES_STRICT == '1' and #skipped > 0 then os.exit(1) end
os.exit(made > 0 and 0 or 1)
