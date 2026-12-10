-- Only commands and autocmds are defined here; everything else loads on use.

if vim.g.loaded_sessman then
  return
end
vim.g.loaded_sessman = 1

-- This nvim's project is where it started: :cd doesn't change it
vim.g.sessman_cwd = vim.g.sessman_cwd or vim.uv.cwd()

local opts = {
  nargs = "*",
  bang = true,
  bar = true,
  complete = function(arglead, cmdline)
    return require("sessman").complete(arglead, cmdline)
  end,
  desc = "Sessions of this project: list, open, new, save, delete",
}
local function command(o)
  require("sessman").command(o)
end

vim.api.nvim_create_user_command("Session", command, opts)
-- Short form, like fugitive's :G. Left alone if :S exists (e.g. vim-abolish).
if vim.fn.exists(":S") ~= 2 then
  vim.api.nvim_create_user_command("S", command, opts)
end

-- g:sessman_autoload: a bare `nvim` loads the session used last in its project
vim.api.nvim_create_autocmd("VimEnter", {
  group = vim.api.nvim_create_augroup("sessman_autoload", {}),
  nested = true, -- the session's own autocmds (SessionLoadPost, BufRead...)
  callback = function()
    if vim.g.sessman_autoload then
      require("sessman").autoload()
    end
  end,
})

vim.api.nvim_create_autocmd("BufReadCmd", {
  group = vim.api.nvim_create_augroup("sessman_buffer", {}),
  pattern = { "sessman://sessions", "sessman://excluded" },
  callback = function(ev)
    require("sessman.buffer").read(ev.buf)
  end,
})

-- Terminals saved beside a session file (lua/sessman/terminal.lua): their
-- placeholders are scratch buffers until SessionLoadPost makes them terminals.
local group = vim.api.nvim_create_augroup("sessman_terminal", {})
vim.api.nvim_create_autocmd("BufReadCmd", {
  group = group,
  pattern = "sessman://terminal/*",
  callback = function(ev)
    vim.bo[ev.buf].buftype = "nofile"
    vim.bo[ev.buf].swapfile = false
  end,
})
local restoring = false
vim.api.nvim_create_autocmd("SessionLoadPost", {
  group = group,
  nested = true, -- the terminals' TermOpen (their window settings, user autocmds)
  callback = function()
    local file = vim.v.this_session
    -- Session files fire it with :doautoall, once per buffer: act once
    if file == "" or restoring then
      return
    end
    restoring = true
    vim.schedule(function()
      restoring = false
    end)
    local errors = require("sessman.terminal").restore(file)
    if #errors > 0 then
      vim.api.nvim_echo({ { "sessman: " .. table.concat(errors, "\n"), "ErrorMsg" } }, true, {})
    end
  end,
})
