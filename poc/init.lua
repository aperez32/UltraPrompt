-- Entry point: nvim -u poc/init.lua (see poc/ultraprompt).
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h')
vim.opt.rtp:prepend(root)
local deps = root .. '/.deps/claudecode.nvim'
if vim.uv.fs_stat(deps) then vim.opt.rtp:append(deps) end
require('up').setup({ claudecode = vim.env.UP_NO_IDE ~= '1' })
