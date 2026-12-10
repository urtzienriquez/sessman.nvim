--- :checkhealth sessman: what sessman does here, and whether it can.

local M = {}

local fn = vim.fn

local function readable(path)
  local f = io.open(path, "rb")
  if f then
    f:close()
    return true
  end
  return false
end

function M.check()
  local h = vim.health
  local sessman = require("sessman")

  h.start("sessman: this nvim")
  if fn.has("nvim-0.12") == 0 then
    h.error("Nvim 0.12+ is needed")
  else
    h.ok("Nvim " .. tostring(vim.version()))
  end
  h.info("Project: " .. fn.fnamemodify(sessman.project(), ":~") .. " (fixed for this nvim: :cd doesn't change it)")
  local cur = sessman.current()
  if cur then
    h.info(("Session %s, file %s"):format(cur.name, fn.fnamemodify(cur.file, ":~")))
    if vim.g.sessman_load_error then
      h.warn("Loading it failed: " .. vim.g.sessman_load_error, {
        "Autosave is off for it until you :Session save",
      })
    end
  else
    h.info("Unnamed (no session): :Session save {name} gives it one")
  end

  h.start("sessman: where things are")
  local saved = #vim.tbl_filter(function(s)
    return s.saved
  end, sessman.list())
  local dir = vim.fs.dirname(sessman.session(sessman.project(), "x").file)
  h.info(("Session files of this project: %s (%d saved)"):format(fn.fnamemodify(dir, ":~"), saved))

  h.start("sessman: other projects (:Session project)")
  local extra = vim.g.sessman_projects
  if type(extra) == "function" then
    h.info("g:sessman_projects: a function")
  elseif type(extra) == "table" and #extra > 0 then
    h.info("g:sessman_projects: " .. table.concat(extra, ", "))
  else
    h.info("Projects with sessions are offered (add more with g:sessman_projects)")
  end
  if vim.g.sessman_zoxide == false then
    h.info("zoxide: off (g:sessman_zoxide)")
  elseif fn.executable("zoxide") == 1 then
    h.ok("zoxide's directories are offered too")
  else
    h.info("zoxide not found: install it to have its directories offered")
  end
  h.info(("%d projects to move to"):format(#sessman.projects()))

  h.start("sessman: saving and loading")
  if vim.g.sessman_autosave then
    h.ok("Autosave is on: saved sessions are kept up to date")
  else
    h.info("Autosave is off: sessions are saved by :Session save only (vim.g.sessman_autosave = true)")
  end
  if vim.g.sessman_autoload then
    h.ok("Autoload is on: a bare `nvim` loads the session used last in its project")
  else
    h.info("Autoload is off (vim.g.sessman_autoload = true)")
  end
  h.info(vim.g.sessman_shada and "Every session has its own ShaDa (g:sessman_shada)" or "Sessions share the global ShaDa")
  if vim.g.sessman_exclude and #vim.g.sessman_exclude > 0 then
    h.info("Left out of session files (and kept when switching): " .. table.concat(vim.g.sessman_exclude, ", "))
  end

  h.start("sessman: terminals")
  if readable("/proc/self/cmdline") then
    h.ok("Terminals are saved with their program, its directory and what runs in a shell's foreground")
  else
    h.warn("No /proc: terminals are saved with the command they were started with only")
  end
  local n = vim.g.sessman_scrollback
  h.info(("Up to %d lines of text saved per terminal"):format(type(n) == "number" and n or 2000))
end

return M
