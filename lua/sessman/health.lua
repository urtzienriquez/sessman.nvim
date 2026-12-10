--- :checkhealth sessman: what sessman does on this system, and whether it can.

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
    h.error("Nvim 0.12+ is needed (:connect)")
  else
    h.ok("Nvim " .. tostring(vim.version()))
  end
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
  local list = sessman.list()
  local saved, open, gone = 0, 0, {}
  for _, s in ipairs(list) do
    if not s.plain then
      saved = saved + (s.saved and 1 or 0)
      open = open + (s.server and 1 or 0)
      if s.missing then
        gone[#gone + 1] = ("%s:%s"):format(fn.fnamemodify(s.project, ":~"), s.name)
      end
    end
  end
  local dir = vim.fs.dirname(vim.fs.dirname(sessman.session(false, "x").file))
  h.info(("Session files: %s (%d saved)"):format(fn.fnamemodify(dir, ":~"), saved))
  h.info(("Open sessions: %d; their sockets in %s"):format(open, fn.fnamemodify(fn.stdpath("run") .. "/sessman", ":~")))
  if #gone > 0 then
    h.warn("Sessions whose project folder is gone (moved or renamed?): " .. table.concat(gone, ", "), {
      "Move the folder back, or :Session delete them",
    })
  end

  h.start("sessman: surviving a terminal crash")
  if vim.g.sessman_scope == false then
    h.info("g:sessman_scope is false: sessions stay in the terminal's cgroup")
  elseif fn.has("linux") == 0 then
    h.info("Not Linux: no systemd scopes (sessions still outlive their terminal)")
  elseif fn.executable("systemd-run") == 0 then
    h.warn("systemd-run not found: a terminal emulator run as a systemd service takes its sessions along when it crashes")
  else
    local ok = vim.system({ "systemd-run", "--user", "--scope", "--quiet", "--collect", "true" }):wait(2000).code == 0
    if ok then
      h.ok("Open sessions run in systemd scopes of their own: a crashing terminal can't take them along")
    else
      h.warn("systemd-run --user --scope fails: no user systemd instance?")
    end
    local cgroup = io.open("/proc/self/cgroup")
    local line = cgroup and cgroup:read("*a") or ""
    if cgroup then
      cgroup:close()
    end
    if cur and line:find("/sessman-", 1, true) then
      h.ok("This session is in its own scope")
    elseif cur then
      h.warn("This session isn't in a scope of its own yet", { "It moves into one when it starts serving: restart it" })
    end
  end

  h.start("sessman: saving")
  if vim.g.sessman_autosave then
    h.ok("Autosave is on: saved sessions are kept up to date")
  else
    h.info("Autosave is off: sessions are saved by :Session save only (vim.g.sessman_autosave = true)")
  end
  h.info(vim.g.sessman_shada and "Every session has its own ShaDa (g:sessman_shada)" or "Sessions share the global ShaDa")
  if vim.g.sessman_exclude and #vim.g.sessman_exclude > 0 then
    h.info("Left out of session files: " .. table.concat(vim.g.sessman_exclude, ", "))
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
