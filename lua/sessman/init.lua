--- Sessions (:mksession files) per project: save them, switch between the
--- sessions of the project this nvim is in. Moving between nvims (another
--- project) is :connect's job, not sessman's.

local M = {}

local api, fn, fs, uv = vim.api, vim.fn, vim.fs, vim.uv

---@class sessman.Entry
---@field project string Directory (the project root)
---@field name string
---@field file string
---@field shada string
---@field saved? boolean Has a session file
---@field current? boolean
---@field mtime? integer

local function err(msg)
  api.nvim_echo({ { "sessman: " .. msg, "ErrorMsg" } }, true, {})
end

local function yes(question)
  return fn.confirm(question, "&Yes\n&No", 2) == 1
end

local function valid(name)
  return name:match("^[^/:%s]+$") ~= nil
end

local function dir()
  return fs.normalize(vim.g.sessman_dir or (fn.stdpath("data") .. "/session"))
end

local function abspath(path)
  return fs.normalize(fn.fnamemodify(fn.expand(path), ":p"))
end

--- The project of a directory: its root by g:sessman_root_markers (like LSP's
--- root_markers), else the directory.
local function root(path)
  return fs.root(path, vim.g.sessman_root_markers or { ".git" }) or path
end

-- Session directories: the project path with "/" -> "%"
local function encode(project)
  return (project:gsub("/", "%%"))
end

---@param project string
---@param name string
---@return sessman.Entry
function M.session(project, name)
  local base = fs.joinpath(dir(), encode(project), name)
  return { project = project, name = name, file = base .. ".vim", shada = base .. ".shada" }
end

---@return sessman.Entry? nil in an unnamed nvim
function M.current()
  local id = vim.g.sessman_session
  return id and M.session(id.project, id.name) or nil
end

--- The project of this nvim: its session's, else the one :Session project
--- moved it to, else the root of the directory it started in. :cd doesn't
--- change it.
---@return string
function M.project()
  local cur = M.current()
  if cur then
    return cur.project
  end
  return vim.g.sessman_project or root(fs.normalize(vim.g.sessman_cwd or fn.getcwd()))
end

--- Where the name of the session used last in `project` is kept.
local function last_file(project)
  return fs.joinpath(dir(), encode(project), ".last")
end

local function write_last(s)
  fn.mkdir(fs.dirname(s.file), "p")
  fn.writefile({ s.name }, last_file(s.project))
end

---@return string? name
function M.last(project)
  local ok, lines = pcall(fn.readfile, last_file(project or M.project()))
  return ok and lines[1] or nil
end

--- The sessions of this project (and this one, if not saved yet).
---@return sessman.Entry[]
function M.list()
  local project, out = M.project(), {}
  local cur = M.current()
  for file, type in fs.dir(fs.joinpath(dir(), encode(project))) do
    if type == "file" and file:sub(-4) == ".vim" then
      local s = M.session(project, file:sub(1, -5))
      local stat = uv.fs_stat(s.file)
      s.saved, s.mtime = true, stat and stat.mtime.sec
      s.current = cur and cur.name == s.name or nil
      out[#out + 1] = s
    end
  end
  if cur and not vim.iter(out):any(function(s)
    return s.current
  end) then
    cur.current = true
    out[#out + 1] = cur
  end
  return out
end

--- A session of this project by name (possibly a new one).
---@return sessman.Entry?
---@return string? error
function M.resolve(name)
  if name:find("[:/]") then
    return nil, ("'%s': sessions are of this project (%s); for another, use another nvim (:connect)"):format(
      name,
      fn.fnamemodify(M.project(), ":~")
    )
  elseif not valid(name) then
    return nil, "invalid session name: " .. name
  end
  for _, s in ipairs(M.list()) do
    if s.name == name then
      return s
    end
  end
  return M.session(M.project(), name)
end

--- Buffers matching g:sessman_exclude (autocmd-style patterns, on the name's
--- tail, or the full name if the pattern has a "/").
local function excluded()
  local out, patterns = {}, {}
  for _, p in ipairs(vim.g.sessman_exclude or {}) do
    patterns[#patterns + 1] = { full = p:find("/") ~= nil, re = fn.glob2regpat(p) }
  end
  if #patterns == 0 then
    return out
  end
  for _, buf in ipairs(api.nvim_list_bufs()) do
    local name = api.nvim_buf_get_name(buf)
    for _, p in ipairs(patterns) do
      if name ~= "" and fn.match(p.full and name or fs.basename(name), p.re) ~= -1 then
        out[buf] = true
        break
      end
    end
  end
  return out
end

local function own_buffer(buf)
  local name = api.nvim_buf_get_name(buf)
  return name == "sessman://sessions" or name == "sessman://excluded"
end

--- Remove sessman's buffers, so :mksession doesn't record them. Deleting a
--- buffer closes its windows, or shows another buffer in a last window.
local function remove_own_buffers()
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if own_buffer(buf) then
      pcall(api.nvim_buf_delete, buf, { force = true })
    end
  end
end

local function quietly(f, ...)
  local ei = vim.o.eventignore
  vim.o.eventignore = "all"
  local ok, e = pcall(f, ...)
  vim.o.eventignore = ei
  if not ok then
    error(e, 0)
  end
  return e
end

--- :mksession without the excluded buffers: no :badd, and their windows show
--- "sessman://excluded", which closes itself on restore (buffer.lua).
--- Terminals are recorded beside the file instead (terminal.lua). With
--- `keep_own`, sessman's buffers are treated as excluded rather than removed.
---@param file string
---@param keep_own? boolean
local function mksession(file, keep_own)
  local skip = excluded()
  if keep_own then
    for _, buf in ipairs(api.nvim_list_bufs()) do
      skip[buf] = own_buffer(buf) or skip[buf]
    end
  end
  local placeholder, swapped, restore = nil, {}, {}
  -- Windows show other buffers only while the file is written: no autocmds
  local ei = vim.o.eventignore
  vim.o.eventignore = "all"
  if next(skip) then
    placeholder = api.nvim_create_buf(false, false)
    api.nvim_buf_set_name(placeholder, "sessman://excluded")
    for buf in pairs(skip) do
      restore[buf] = { listed = vim.bo[buf].buflisted, hidden = vim.bo[buf].bufhidden }
      vim.bo[buf].buflisted, vim.bo[buf].bufhidden = false, "hide"
    end
    for _, win in ipairs(api.nvim_list_wins()) do
      local buf = api.nvim_win_get_buf(win)
      if skip[buf] then
        swapped[win] = buf
        api.nvim_win_set_buf(win, placeholder)
      end
    end
  end

  local terminal = require("sessman.terminal")
  local pok, terms = pcall(terminal.prepare, skip)
  vim.o.eventignore = ei
  local ok, e = pok, terms
  if pok then
    ok, e = pcall(vim.cmd, "mksession! " .. fn.fnameescape(file))
    quietly(terminal.unprepare, terms)
    if ok then
      terminal.write(file, terms)
    end
  end
  vim.o.eventignore = "all"

  for win, buf in pairs(swapped) do
    if api.nvim_win_is_valid(win) then
      api.nvim_win_set_buf(win, buf)
    end
  end
  for buf, o in pairs(restore) do
    if api.nvim_buf_is_valid(buf) then
      vim.bo[buf].buflisted, vim.bo[buf].bufhidden = o.listed, o.hidden
    end
  end
  if placeholder then
    pcall(api.nvim_buf_delete, placeholder, { force = true })
  end
  vim.o.eventignore = ei
  if not ok then
    error(e, 0)
  end
end

local saving = false
-- Quitting: saved once, at VimLeavePre, while its terminals still run
local leaving = false

--- Keep the current session saved (g:sessman_autosave): soon after the layout
--- or buffer list changes, and when nvim quits.
function M.watch()
  local group = api.nvim_create_augroup("sessman_session", { clear = true })
  api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      pcall(M.autosave)
      leaving = true
    end,
  })
  local timer
  api.nvim_create_autocmd({ "BufAdd", "BufDelete", "WinNew", "WinClosed", "TabNew", "TabClosed", "TermOpen", "VimResized", "DirChanged", "BufWritePost" }, {
    group = group,
    callback = function()
      if not vim.g.sessman_autosave or saving then
        return
      end
      timer = timer or uv.new_timer()
      timer:stop()
      timer:start(2000, 0, vim.schedule_wrap(M.autosave))
    end,
  })
end

local function detach()
  pcall(api.nvim_del_augroup_by_name, "sessman_session")
end

--- Source the current session's file. Like :source it goes on after an error;
--- the last error is kept in g:sessman_load_error, and stops autosave from
--- overwriting the file.
function M.load_file()
  local s = M.current()
  if not s then
    return
  end
  vim.v.errmsg = ""
  -- :source doesn't set it, and SessionLoadPost needs it (plugin/sessman.lua)
  vim.v.this_session = s.file
  vim.cmd("silent! source " .. fn.fnameescape(s.file))
  if vim.v.errmsg ~= "" then
    vim.g.sessman_load_error = vim.v.errmsg
  end
end

--- Whether the current session would autosave now (but for the mode).
local function autosaves()
  local s = M.current()
  return not leaving
    and vim.g.sessman_autosave
    and s
    and not vim.g.SessionLoad
    and not vim.g.sessman_load_error
    and uv.fs_stat(s.file) ~= nil
end

--- Save the current session; in an unnamed nvim, `name` gives it one; in a
--- session, another name saves it as that one (like :saveas).
--- `auto`: an autosave (silent, leaves sessman's buffers open).
---@param name? string
---@param opts? { bang?: boolean, shada?: boolean, auto?: boolean }
function M.save(name, opts)
  opts = opts or {}
  local s = M.current()
  local saved_as -- the session this one was, when saved under another name

  if name and not opts.auto then
    local target, msg = M.resolve(name)
    if not target then
      return err(msg)
    elseif not (s and target.name == s.name) then
      if target.saved and not opts.bang then
        return err(target.name .. " exists (add ! to override)")
      end
      -- Its own ShaDa goes along
      opts.shada = opts.shada or (s and vim.o.shadafile ~= "" and abspath(vim.o.shadafile) == s.shada)
      saved_as = s
      s = target
      vim.g.sessman_session = { project = s.project, name = s.name }
      M.watch()
    end
  elseif not s then
    return err("argument required: a name for this session")
  end

  if not opts.auto then
    remove_own_buffers()
  end
  fn.mkdir(fs.dirname(s.file), "p")
  saving = true -- its placeholder buffers mustn't schedule another autosave
  local ok, e = pcall(mksession, s.file, opts.auto)
  saving = false
  if not ok then
    error(e, 0)
  end
  vim.v.this_session = s.file
  write_last(s)
  -- Saved by hand: what a failed load left out is now this session
  vim.g.sessman_load_error = nil

  -- Asked for, or already the session's: keep its ShaDa up to date
  local shada = opts.shada
    or vim.g.sessman_shada
    or (vim.o.shadafile ~= "" and abspath(vim.o.shadafile) == s.shada)
    or uv.fs_stat(s.shada) ~= nil
  if shada then
    vim.cmd("wshada! " .. fn.fnameescape(s.shada))
    vim.o.shadafile = s.shada
  end
  if not opts.auto then
    local msg = "Saved session " .. s.name .. (shada and " with its ShaDa" or "")
    if saved_as and uv.fs_stat(saved_as.file) then
      msg = msg .. " (" .. saved_as.name .. " is still saved as it was)"
    end
    api.nvim_echo({ { msg } }, false, {})
  end
end

--- Save this session if it autosaves (g:sessman_autosave): it has a file, and
--- loading it didn't fail (that would overwrite what failed to load).
function M.autosave()
  if not autosaves() or fn.mode():match("^[cr]") then
    return
  end
  local ok, e = pcall(M.save, nil, { auto = true })
  if not ok then
    err("autosave failed: " .. tostring(e))
  end
end

--- A buffer whose changes would be lost.
local function unsaved()
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if vim.bo[buf].modified and (vim.bo[buf].buftype == "" or vim.bo[buf].buftype == "acwrite") then
      return buf
    end
  end
end

--- Close everything of the session we leave: its windows, tab pages, listed
--- buffers and terminals. Excluded buffers (g:sessman_exclude, e.g. a REPL)
--- stay, hidden; so do other plugins' unlisted buffers.
local function clear()
  local keep = excluded()
  vim.cmd("silent! tabonly! | silent! only! | enew!")
  local empty = api.nvim_get_current_buf()
  for _, buf in ipairs(api.nvim_list_bufs()) do
    local wipe = buf ~= empty
      and not keep[buf]
      and (vim.bo[buf].buflisted or vim.bo[buf].buftype == "terminal" or own_buffer(buf) or fn.bufwinid(buf) ~= -1)
    if wipe then
      pcall(api.nvim_buf_delete, buf, { force = true })
    end
  end
  -- Floating windows of what stayed
  for _, win in ipairs(api.nvim_list_wins()) do
    if api.nvim_win_get_config(win).relative ~= "" then
      pcall(api.nvim_win_close, win, true)
    end
  end
end

--- Point 'shadafile' at session s's ShaDa if it has one (or every session
--- does, g:sessman_shada), else back at the global one; then read it.
local function use_shada(s, before)
  local own = vim.g.sessman_shada or uv.fs_stat(s.shada) ~= nil
  local target = own and s.shada or ""
  if target == "" and before == "" then
    return
  end
  vim.o.shadafile = target
  if target == "" or uv.fs_stat(target) then
    pcall(vim.cmd, "rshada!")
  end
end

--- An error if leaving now would lose unsaved changes (unless `bang`).
---@return boolean ok
local function can_leave(bang)
  local buf = unsaved()
  if buf and not bang then
    local what = api.nvim_buf_get_name(buf)
    what = what == "" and "a buffer" or fn.fnamemodify(what, ":~:.")
    err(("%s has unsaved changes (add ! to discard them)"):format(what))
    return false
  end
  return true
end

--- Leave the current session (saving it if it autosaves) and close
--- everything. Returns the 'shadafile' it had, or nil if saving failed.
---@return string?
local function leave()
  local cur = M.current()
  if cur and autosaves() then
    local ok, e = pcall(M.save, nil, { auto = true })
    if not ok then
      err(("saving %s failed, staying: %s"):format(cur.name, tostring(e)))
      return nil
    end
  end
  local shada_before = vim.o.shadafile
  if cur and shada_before ~= "" and abspath(shada_before) == cur.shada then
    pcall(vim.cmd, "wshada!")
  end
  detach()
  clear()
  vim.g.sessman_load_error = nil
  return shada_before
end

--- Make s the current session: load it from its file, or start it empty.
local function enter(s, shada_before)
  vim.g.sessman_session = { project = s.project, name = s.name }
  vim.g.sessman_project = s.project
  use_shada(s, shada_before)
  if s.saved then
    M.load_file()
    write_last(s)
    local e = vim.g.sessman_load_error
    if e then
      vim.schedule(function()
        api.nvim_echo({
          { ("sessman: loading %s failed: %s\n"):format(s.name, e), "ErrorMsg" },
          { "Autosave is off for this session until you :Session save it." },
        }, true, {})
      end)
    end
  else
    -- A new session starts in the project, unless we are in it already
    local cwd = fs.normalize(fn.getcwd())
    if not (cwd == s.project or vim.startswith(cwd, s.project .. "/")) and fn.isdirectory(s.project) == 1 then
      fn.chdir(s.project)
    end
    M.save(nil, { auto = true }) -- so it exists
    api.nvim_echo({ { "New session " .. s.name } }, false, {})
  end
  M.watch()
end

--- Switch to session `name` of this project: save the one we leave (if it
--- autosaves), close it, and load `name` from its file, or start it empty
--- (asking first, unless `create`). `bang` discards unsaved changes.
---@param name string
---@param opts? { bang?: boolean, create?: boolean }
function M.switch(name, opts)
  opts = opts or {}
  local s, msg = M.resolve(name)
  if not s then
    return err(msg)
  end
  local cur = M.current()
  if s.current then
    return api.nvim_echo({ { "Already in session " .. s.name } }, false, {})
  elseif not can_leave(opts.bang) then
    return
  end
  if not s.saved and not opts.create then
    if not yes(("Create session %s in %s?"):format(s.name, fn.fnamemodify(s.project, ":~"))) then
      return
    end
  end
  local shada_before = leave()
  if shada_before then
    vim.g.sessman_previous = cur and cur.name or nil
    enter(s, shada_before)
  end
end

--- Move this nvim to the project of directory `path` (its root): leave this
--- session, :cd there, and load the session used last in it, if any (else
--- it is unnamed). "-": the project this nvim was in before.
---@param path string
---@param opts? { bang?: boolean }
function M.switch_project(path, opts)
  opts = opts or {}
  if path == "-" then
    path = vim.g.sessman_previous_project
    if not path then
      return err("no previous project")
    end
  end
  local target = abspath(path)
  if fn.isdirectory(target) == 0 then
    return err("not a directory: " .. fn.fnamemodify(target, ":~"))
  end
  local project = root(target)
  local before = M.project()
  if project == before then
    return api.nvim_echo({ { "Already in project " .. fn.fnamemodify(project, ":~") } }, false, {})
  end
  if not can_leave(opts.bang) then
    return
  end
  local shada_before = leave()
  if not shada_before then
    return
  end
  vim.g.sessman_previous_project = before
  vim.g.sessman_previous = nil -- (a session name of the other project)
  vim.g.sessman_session = nil
  vim.g.sessman_project = project
  fn.chdir(project)

  local name = M.last(project)
  if name and uv.fs_stat(M.session(project, name).file) then
    enter(M.resolve(name), shada_before)
  else
    if shada_before ~= "" then
      vim.o.shadafile = ""
      pcall(vim.cmd, "rshada!")
    end
    api.nvim_echo({ { "Project " .. fn.fnamemodify(project, ":~") .. " (no session yet: :Session save {name})" } }, false, {})
  end
end

--- Projects to move to, the most likely first: those with sessions (the most
--- recently used first), g:sessman_projects (paths, globs, or a function
--- returning them), then zoxide's directories (if installed, unless
--- g:sessman_zoxide is false). As project roots, without this one.
---@return string[]
function M.projects()
  local out, seen = {}, { [M.project()] = true }
  local function add(path)
    if type(path) ~= "string" or path == "" then
      return
    end
    path = fs.normalize(path)
    if fn.isdirectory(path) == 0 then
      return
    end
    local p = root(path)
    if not seen[p] then
      seen[p] = true
      out[#out + 1] = p
    end
  end

  local known = {}
  for dirname, type in fs.dir(dir()) do
    if type == "directory" and dirname:sub(1, 1) == "%" then
      local project = (dirname:gsub("%%", "/"))
      local stat = uv.fs_stat(last_file(project)) or uv.fs_stat(fs.joinpath(dir(), dirname))
      known[#known + 1] = { path = project, t = stat and stat.mtime.sec or 0 }
    end
  end
  table.sort(known, function(a, b)
    return a.t > b.t
  end)
  for _, k in ipairs(known) do
    add(k.path)
  end

  local extra = vim.g.sessman_projects
  if type(extra) == "function" then
    local ok, list = pcall(extra)
    extra = ok and list or {}
  end
  for _, p in ipairs(type(extra) == "table" and extra or {}) do
    for _, path in ipairs(type(p) == "string" and fn.glob(fs.normalize(p), false, true) or {}) do
      add(path)
    end
  end

  if vim.g.sessman_zoxide ~= false and fn.executable("zoxide") == 1 then
    local ok, res = pcall(function()
      return vim.system({ "zoxide", "query", "--list" }, { text = true }):wait(1000)
    end)
    if ok and res.code == 0 then
      for _, path in ipairs(vim.split(res.stdout or "", "\n", { trimempty = true })) do
        add(path)
      end
    end
  end
  return out
end

--- vim.ui.select a project to move to (with the session it would load).
---@param opts? { bang?: boolean }
function M.pick_project(opts)
  local items = M.projects()
  if #items == 0 then
    return err("no other project known: :Session project {dir}")
  end
  local labels, width = {}, 0
  for _, p in ipairs(items) do
    labels[p] = fn.fnamemodify(p, ":~")
    width = math.max(width, fn.strdisplaywidth(labels[p]))
  end
  vim.ui.select(items, {
    prompt = "Project ",
    format_item = function(p)
      local last = M.last(p)
      return last and (labels[p] .. (" "):rep(width - fn.strdisplaywidth(labels[p]) + 3) .. last) or labels[p]
    end,
  }, function(p)
    if p then
      vim.schedule(function() -- after the picker closed
        M.switch_project(p, opts)
      end)
    end
  end)
end

--- Start a new, empty session `name` (an error if it exists).
---@param opts? { bang?: boolean }
function M.new(name, opts)
  local s, msg = M.resolve(name)
  if not s then
    return err(msg)
  elseif s.saved or s.current then
    return err(("%s exists; to go there: :Session %s"):format(s.name, s.name))
  end
  M.switch(name, { bang = opts and opts.bang, create = true })
end

--- The session this nvim was in before this one (else the one used last).
---@return string?
function M.previous()
  local cur = M.current()
  for _, name in ipairs({ vim.g.sessman_previous or false, M.last() or false }) do
    if name and not (cur and cur.name == name) and uv.fs_stat(M.session(M.project(), name).file) then
      return name
    end
  end
end

local function ago(t)
  local d = os.time() - t
  for _, unit in ipairs({ { 86400, "d" }, { 3600, "h" }, { 60, "m" } }) do
    if d >= unit[1] then
      return ("%d%s ago"):format(math.floor(d / unit[1]), unit[2])
    end
  end
  return "just now"
end
M.ago = ago

--- vim.ui.select another session of this project, the last saved first.
---@param opts? { bang?: boolean }
function M.pick(opts)
  local items = vim.tbl_filter(function(s)
    return not s.current and s.saved
  end, M.list())
  if #items == 0 then
    return err("no other session in " .. fn.fnamemodify(M.project(), ":~"))
  end
  table.sort(items, function(a, b)
    return (a.mtime or 0) > (b.mtime or 0)
  end)
  local width = 0
  for _, s in ipairs(items) do
    width = math.max(width, fn.strdisplaywidth(s.name))
  end
  vim.ui.select(items, {
    prompt = "Session ",
    format_item = function(s)
      return s.name .. (" "):rep(width - fn.strdisplaywidth(s.name) + 3) .. ago(s.mtime or os.time())
    end,
  }, function(s)
    if s then
      vim.schedule(function() -- after the picker closed
        M.switch(s.name, opts)
      end)
    end
  end)
end

--- Delete sessions (one entry or a list). Deleting this one leaves the layout
--- as it is, unnamed.
function M.delete(s)
  local all = s.file and { s } or s
  all = vim.tbl_filter(function(x)
    return x.file ~= nil
  end, all)
  if #all == 0 then
    return
  elseif not yes(#all == 1 and ("Delete session " .. all[1].name .. "?") or ("Delete %d sessions?"):format(#all)) then
    return
  end
  for _, x in ipairs(all) do
    if x.current then
      -- It writes its ShaDa when it quits: point it back to the global one,
      -- or the deleted file comes back
      vim.o.shadafile = ""
      vim.g.sessman_session = nil
      detach()
    end
    os.remove(x.file)
    os.remove(x.shada)
    require("sessman.terminal").remove(x.file)
    if M.last(x.project) == x.name then
      os.remove(last_file(x.project))
    end
    if vim.g.sessman_previous == x.name then
      vim.g.sessman_previous = nil
    end
    fn.delete(fs.dirname(x.file), "d") -- only if empty
  end
end

--- On VimEnter, with g:sessman_autoload: a bare `nvim` (no files, nothing
--- read from stdin) loads the session used last in its project.
function M.autoload()
  if M.current() or fn.argc() > 0 or api.nvim_buf_line_count(0) > 1 or fn.getline(1) ~= "" then
    return
  end
  local name = M.last()
  if name and uv.fs_stat(M.session(M.project(), name).file) then
    M.switch(name)
  end
end

local subcommands = { "open", "new", "save", "delete", "project" }

local function filter(items, arglead)
  return arglead == "" and items or fn.matchfuzzy(items, arglead)
end

---@param arglead string
---@param cmdline? string
---@return string[]
function M.complete(arglead, cmdline)
  -- Arguments after :Session or :S (modifiers are lowercase)
  local args = (cmdline or ""):match("%f[%w]S%w*!?%s+(.*)$") or ""
  local words = vim.split(args, "%s+", { trimempty = true })
  local position = #words + (arglead == "" and 1 or 0)
  local sub = words[1]
  if position > 2 or (position == 2 and not vim.tbl_contains(subcommands, sub)) or sub == "new" and position == 2 then
    return {}
  elseif sub == "project" then
    -- Known projects (as ~/path), then any directory
    local items = vim.tbl_map(function(p)
      return fn.fnamemodify(p, ":~")
    end, M.projects())
    items = filter(items, arglead)
    if arglead ~= "" then
      for _, d in ipairs(fn.getcompletion(arglead, "dir")) do
        if not vim.tbl_contains(items, d) then
          items[#items + 1] = d
        end
      end
    end
    table.insert(items, 1, "-")
    return arglead == "" and items or vim.tbl_filter(function(i)
      return i ~= "-"
    end, items)
  end
  local items = {}
  for _, s in ipairs(M.list()) do
    -- save: under its own name or another's (overwrite); else not this one
    if sub == "save" or (sub == "delete" and s.saved) or (sub ~= "delete" and not s.current) then
      items[#items + 1] = s.name
    end
  end
  table.sort(items)
  if position == 1 then
    table.insert(items, 1, "-")
    items = vim.list_extend(vim.deepcopy(subcommands), items)
  end
  return filter(items, arglead)
end

--- :Session and :S
function M.command(o)
  local args = o.fargs
  local sub, target = args[1], args[2]
  local bang = o.bang
  if not sub then
    return require("sessman.buffer").open(o.mods)
  elseif not vim.tbl_contains(subcommands, sub) then
    -- :Session {name}: switch to it (one named like a subcommand: :Session open {name})
    if #args > 1 then
      return err(("unknown subcommand '%s' (%s)"):format(sub, table.concat(subcommands, ", ")))
    end
    target = sub
    sub = "open"
  elseif #args > 2 then
    return err("too many arguments")
  end

  if sub == "project" and not target then
    return M.pick_project({ bang = bang })
  elseif sub == "project" then
    return M.switch_project(target, { bang = bang })
  elseif sub == "open" and not target then
    return M.pick({ bang = bang })
  elseif sub == "open" and target == "-" then
    local prev = M.previous()
    if not prev then
      return err("no previous session")
    end
    return M.switch(prev, { bang = bang })
  elseif sub == "open" then
    return M.switch(target, { bang = bang })
  elseif sub == "save" and not target and not M.current() then
    -- Unnamed: fill in the command for its name (as the list's `s` does)
    return api.nvim_feedkeys(bang and ":Session! save " or ":Session save ", "ni", false)
  elseif sub == "save" then
    return M.save(target, { bang = bang })
  elseif not target then
    return err(("argument required: :Session %s {name}"):format(sub))
  elseif sub == "new" then
    return M.new(target, { bang = bang })
  elseif sub == "delete" then
    local s, msg = M.resolve(target)
    if not s then
      return err(msg)
    elseif not s.saved and not s.current then
      return err("no session " .. target)
    end
    return M.delete(s)
  end
end

return M
