-- `ultraprompt doctor`: is this machine ready to run ULTRAPROMPT?
--
--   nvim -l lua/up/doctor.lua <repo root> [--no-keys]
--
-- Runs outside the app (bin/ultraprompt calls it), so it can check the
-- Neovim it was started with and talk to the terminal directly. It reuses
-- the app's own agent registry, so new adapters show up here by themselves.
-- Checks: Neovim, the pieces scripts/deps.sh builds, agent CLIs (and their
-- versions), the command-line tools the app calls, the terminal (colors,
-- size) and, when there is a keyboard, whether Alt reaches programs (on a
-- Mac, Option must be set to send Alt). Exits 1 when something blocks.

local uv = vim.uv
local root = assert(arg[1], 'usage: nvim -l lua/up/doctor.lua <repo root> [--no-keys]')
local no_keys = vim.tbl_contains(arg, '--no-keys')
vim.opt.rtp:prepend(root)

local is_tty = uv.guess_handle(1) == 'tty'
local function paint(code, s) return is_tty and ('\27[' .. code .. 'm' .. s .. '\27[0m') or s end
local MARK = {
  ok = paint('32', '✓'), warn = paint('33', '!'), fail = paint('31', '✗'), info = paint('36', '·'),
}
local fails, warns = 0, 0

local function say(s) io.write(s, '\n') end
local function head(s) say(''); say(paint('1', s)) end
-- one result line, with an optional hint under it
local function check(kind, text, hint)
  if kind == 'fail' then fails = fails + 1 elseif kind == 'warn' then warns = warns + 1 end
  say('  ' .. MARK[kind] .. ' ' .. text)
  if hint then
    for l in hint:gmatch('[^\n]+') do say('      ' .. paint('2', l)) end
  end
end
local function exists(p) return uv.fs_stat(p) ~= nil end
local function has(bin) return vim.fn.executable(bin) == 1 end

say(paint('1;36', 'ULTRAPROMPT doctor'))
say(paint('2', root))

-- ---- version ----------------------------------------------------------------------

head('ULTRAPROMPT')
local update = require('up.update')
local cur = update.current()
if not cur then
  check('info', 'a source checkout: update it with git pull')
else
  local r = vim.system({ 'curl', '-s', '-o', '/dev/null', '--max-time', '5', '-w', '%{redirect_url}',
    'https://github.com/' .. update.REPO .. '/releases/latest' }, { text = true }):wait(7000)
  local latest = r and r.code == 0 and (r.stdout or ''):match('/tag/(v[%d%.]+)$') or nil
  if latest and update.newer(latest, cur) then
    check('warn', cur .. ': ' .. latest .. ' is out', 'ultraprompt update')
  else
    check('ok', cur .. (latest and ' (the latest)' or ' (couldn\'t check for a newer one)'))
  end
end

-- ---- Neovim ------------------------------------------------------------------------

head('Neovim')
local v = vim.version()
local vs = string.format('%d.%d.%d', v.major, v.minor, v.patch)
if vim.fn.has('nvim-0.12') == 1 then
  check('ok', 'Neovim ' .. vs .. ' (' .. vim.v.progpath .. ')')
else
  check('fail', 'Neovim ' .. vs .. ' is too old: ULTRAPROMPT needs 0.12 or newer', 'brew upgrade neovim')
end

-- ---- what scripts/deps.sh builds ----------------------------------------------------

head('Built pieces (scripts/deps.sh)')
local deps = root .. '/.deps'
local fonts = 0
if exists(deps .. '/fonts') then
  for _, t in vim.fs.dir(deps .. '/fonts') do if t == 'file' then fonts = fonts + 1 end end
end
local pieces = {
  { deps .. '/claudecode.nvim', 'claudecode.nvim', "Claude Code's IDE side: diffs, selection, @-mentions" },
  { deps .. '/donut/donut', 'donut', 'the spinning donut' },
  { deps .. '/3d-ascii-viewer/3d-ascii-viewer', '3d-ascii-viewer', 'DAEMON, the wingman, the psychic' },
  { deps .. '/sfx/sfx', 'sound player', 'single sound player: each sound starts its own afplay (more CPU)' },
  { deps .. '/models/face.json', "DAEMON's face", 'DAEMON' },
  { deps .. '/models/spacekit/Models/OBJ format/craft_speederA.obj', "the wingman's ship", 'the wingman' },
  { deps .. '/models/brain.obj', "the psychic's brain", 'THE GREAT GREPPO' },
}
local missing = 0
for _, p in ipairs(pieces) do
  if exists(p[1]) then check('ok', p[2])
  else
    missing = missing + 1
    check('warn', p[2] .. ' missing: no ' .. p[3])
  end
end
if fonts >= 24 then check('ok', fonts .. ' banner fonts')
else
  missing = missing + 1
  check('warn', fonts .. ' of 24 banner fonts: banners fall back to fewer styles')
end
if missing > 0 then say('      ' .. paint('2', 'fix: reinstall, or run ' .. root .. '/scripts/deps.sh')) end
-- voices: pre-rendered in a release; in a source checkout the effect runs live (Python)
local voices = 0
if exists(root .. '/voices') then
  for _, t in vim.fs.dir(root .. '/voices') do if t == 'file' then voices = voices + 1 end end
end
if voices > 0 then check('ok', voices .. ' voice lines, pre-rendered')
elseif exists(deps .. '/pyenv/bin/python') then check('ok', "voice effects rendered live (Python environment)")
else check('info', "the Elder Spiral speaks in his plain voice (no pre-rendered voices, no Python environment)") end

-- ---- agents --------------------------------------------------------------------------

head('Agents')
local INSTALL = {
  claude = 'brew install --cask claude-code',
  copilot = 'brew install --cask copilot-cli   (not `brew install copilot`: that is an AWS tool)',
  codex = 'brew install --cask codex',
  cursor = 'brew install --cask cursor-cli',
  antigravity = 'brew install --cask antigravity-cli',
}
local agents = require('up.agents')
local jobs = {}
for _, a in ipairs(agents.all()) do
  if agents.available(a) then
    jobs[a.name] = vim.system({ a.bin, '--version' }, { text = true })
  end
end
local found = 0
for _, a in ipairs(agents.all()) do
  local job = jobs[a.name]
  if job then
    found = found + 1
    local ok, r = pcall(job.wait, job, 5000)
    local ver = ok and r and r.code == 0 and (r.stdout or ''):match('%d+[%.%d]*%d') or nil
    check('ok', a.label .. (ver and (' ' .. ver) or '') .. paint('2', '  (' .. a.bin .. ')'))
  else
    check('info', paint('2', a.label .. ' not installed: ' .. (INSTALL[a.name] or a.bin)))
  end
end
if found == 0 then
  check('warn', 'no agent CLI installed: install one above, or try `ultraprompt --demo` (fake agents, free)')
end

-- ---- tools the app calls ------------------------------------------------------------

head('Tools')
if has('curl') then check('ok', 'curl (agents report through it)')
else check('fail', 'curl missing: agents can not report what they do', 'install curl') end
if vim.fn.has('mac') == 1 then
  for _, t in ipairs({ { 'afplay', 'sound' }, { 'say', 'voices' }, { 'osascript', 'notifications' } }) do
    if has(t[1]) then check('ok', t[1] .. ' (' .. t[2] .. ')')
    else check('warn', t[1] .. ' missing: no ' .. t[2]) end
  end
else
  check('warn', 'not macOS: sound, voices and notifications are macOS-only for now; everything else works')
end

-- ---- the terminal ------------------------------------------------------------------

head('Terminal')
local term = vim.env.TERM_PROGRAM or vim.env.TERM or '?'
check('info', 'terminal: ' .. term .. (vim.env.TMUX and ' (inside tmux)' or ''))
local ct = (vim.env.COLORTERM or ''):lower()
if ct == 'truecolor' or ct == '24bit' then check('ok', '24-bit color')
else check('warn', '24-bit color not announced (COLORTERM=' .. (vim.env.COLORTERM or 'unset') .. '): colors may look off',
  'Ghostty, iTerm2, WezTerm and kitty all do it') end
if is_tty then
  local tty = uv.new_tty(1, false)
  local w, h = tty:get_winsize()
  tty:close()
  if w and w >= 120 and h >= 30 then check('ok', string.format('%dx%d', w, h))
  elseif w then check('warn', string.format('%dx%d: at least 120x30 fits the sidebar, an agent and the banners', w, h)) end
end

-- Alt: press Alt-x and see what arrives. ESC x is right; anything else
-- means the terminal types a character for Option instead.
local ALT_HINT = {
  ghostty = 'Ghostty: add `macos-option-as-alt = true` to ~/.config/ghostty/config',
  ['iTerm.app'] = 'iTerm2: Settings > Profiles > Keys > Left Option key: Esc+',
  Apple_Terminal = 'Terminal: Settings > Profiles > Keyboard > Use Option as Meta key',
  WezTerm = 'WezTerm: set config.send_composed_key_when_left_alt_is_pressed = false',
  kitty = 'kitty: add `macos_option_as_alt yes` to kitty.conf',
}
local function alt_test()
  local tin = uv.new_tty(0, true)
  if not tin then return nil end
  io.write('  ' .. MARK.info .. ' press ' .. paint('1', 'Alt-x') .. ' (Option-x on a Mac) now… ')
  io.flush()
  local got = ''
  tin:set_mode(1) -- raw: see the bytes as they come
  tin:read_start(function(_, data) if data then got = got .. data end end)
  vim.wait(4000, function() return #got > 0 end, 20)
  vim.wait(150, function() return false end, 20) -- let a two-byte sequence finish
  tin:read_stop()
  tin:set_mode(0)
  tin:close()
  uv.tty_reset_mode()
  io.write('\r\27[2K')
  return got
end
if vim.fn.has('mac') == 1 or vim.env.UP_DOCTOR_KEYS then
  if no_keys or not is_tty or uv.guess_handle(0) ~= 'tty' then
    check('info', 'Alt key: not tested (no keyboard here); run `ultraprompt doctor` in your terminal')
  else
    local got = alt_test()
    if got == '\27x' then
      check('ok', 'Alt reaches programs (Alt-x arrived as ESC x)')
    elseif got == nil or got == '' then
      check('warn', 'Alt key: nothing pressed, not tested')
    else
      check('fail', 'Alt does not reach programs: Alt-x arrived as ' .. vim.inspect(got)
        .. '. ULTRAPROMPT is driven by Alt keys',
        ALT_HINT[vim.env.TERM_PROGRAM or ''] or 'set your terminal to send Option as Alt (Meta/Esc+)')
    end
  end
end

-- ---- summary -----------------------------------------------------------------------

say('')
if fails > 0 then
  say(paint('1;31', string.format('%d problem%s to fix', fails, fails == 1 and '' or 's'))
    .. (warns > 0 and string.format(', %d warning%s', warns, warns == 1 and '' or 's') or ''))
  os.exit(1)
elseif warns > 0 then
  say(paint('1;33', string.format('Ready, with %d warning%s.', warns, warns == 1 and '' or 's')))
else
  say(paint('1;32', 'Ready. Start with `ultraprompt`, then Alt-n.'))
end
os.exit(0)
