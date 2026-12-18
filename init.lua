-- Entry point: nvim -u init.lua (see bin/ultraprompt).
--
-- Runs as NVIM_APPNAME=ultraprompt, so Neovim's config, data and plugin
-- folders are ULTRAPROMPT's own (even system-wide ones become
-- .../ultraprompt/site): the user's Neovim setup and plugins never load here.
if vim.fn.has('nvim-0.12') == 0 then
  io.stderr:write('ULTRAPROMPT needs Neovim 0.12 or newer (this is ' .. tostring(vim.version()) .. ')\n')
  vim.cmd('cquit 1')
end
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h')
vim.opt.rtp:prepend(root)
local deps = root .. '/.deps/claudecode.nvim'
if vim.uv.fs_stat(deps) then vim.opt.rtp:append(deps) end
require('up').setup({ claudecode = vim.env.UP_NO_IDE ~= '1' })
