--- Sessions (:mksession files) named project:name, and the Nvim servers that
--- have them: connect to a session's server, starting one if none has it.
--- The server half is adapted from servery.nvim (MIT, (c) servery.nvim authors).

local M = {}

local api, fn, fs, uv = vim.api, vim.fn, vim.fs, vim.uv

--- A session and/or the server that has it; or a plain server (no session).
---@class sessman.Entry
---@field project string|false Directory, false for global sessions
---@field name string
---@field file string
---@field shada string
---@field sock string
---@field saved? boolean Has a session file
---@field server? boolean Has a server
---@field current? boolean
---@field mtime? integer
---@field cwd? string
---@field active? integer When a UI last left it
---@field plain? boolean A server without a session
---@field pid? integer
---@field missing? boolean Its project directory is gone (moved, renamed...)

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

local function rundir()
  return fs.joinpath(fn.stdpath("run") --[[@as string]], "sessman")
end

local function abspath(path)
  return fs.normalize(fn.fnamemodify(fn.expand(path), ":p"))
end

--- The project of a directory: its root by g:sessman_root_markers (like LSP's
--- root_markers), else the directory.
local function root(path)
  return fs.root(path, vim.g.sessman_root_markers or { ".git" }) or path
end

-- Session directories: the project path with "/" -> "%", or "global"
local function encode(project)
  return project and (project:gsub("/", "%%")) or "global"
end

local function decode(dirname)
  if dirname == "global" then
    return false
  elseif dirname:sub(1, 1) == "%" then
    return (dirname:gsub("%%", "/"))
  end
end

---@param project string|false
---@param name string
---@return sessman.Entry
function M.session(project, name)
  local base = fs.joinpath(dir(), encode(project), name)
  return {
    project = project,
    name = name,
    file = base .. ".vim",
    shada = base .. ".shada",
    -- Short: socket paths are length limited
    sock = fs.joinpath(rundir(), fn.sha256((project or "") .. "\0" .. name):sub(1, 12)),
  }
end

---@return sessman.Entry? nil in a plain nvim
function M.current()
  local id = vim.g.sessman_session
  return id and M.session(id.project, id.name) or nil
end

local function alive(addr)
  if vim.tbl_contains(fn.serverlist(), addr) then
    return true
  end
  local ok, chan = pcall(fn.sockconnect, "pipe", addr)
  if ok and chan > 0 then
    fn.chanclose(chan)
    return true
  end
  return false
end

--- Servers without a session, one per pid.
---@param managed_pids table<integer, true>
---@return sessman.Entry[]
local function plain_servers(managed_pids)
  -- Not serverlist({ peer = true }): it waits for every server to answer
  local own = fn.serverlist()
  local addrs = vim.list_extend({}, own)
  for file, type in fs.dir(fn.stdpath("run")) do
    addrs[#addrs + 1] = type == "socket" and fs.joinpath(fn.stdpath("run"), file) or nil
  end
  local out, seen = {}, {}
  for _, addr in ipairs(addrs) do
    local base = fs.basename(addr)
    local pid = tonumber(base:match("^nvim%.(%d+)%.%d+$"))
    -- A detached remote-ssh session: its local tunnel (:help remote-ssh)
    local host = base:match("^nvim%-ssh%.(.+)%.%x+$")
    if host and not seen[addr] and alive(addr) then
      seen[addr] = true
      out[#out + 1] = { plain = true, ssh = host, name = "ssh://" .. host, sock = addr, server = true }
    elseif pid and not seen[pid] and not managed_pids[pid] and alive(addr) then
      seen[pid] = true
      local current = vim.tbl_contains(own, addr)
      out[#out + 1] = {
        plain = true,
        name = current and fn.getcwd() or uv.fs_readlink("/proc/" .. pid .. "/cwd") or ("pid " .. pid),
        sock = addr,
        server = true,
        current = current and not vim.g.sessman_session or nil,
      }
    end
  end
  return out
end

--- Sessions (session dir), servers that have one (status files beside their
--- sockets) and plain servers. Never blocks on a busy server.
---@return sessman.Entry[]
function M.list()
  local by_key, out = {}, {}
  local function get(project, name)
    local key = (project or "") .. "\0" .. name
    if not by_key[key] then
      by_key[key] = M.session(project, name)
      out[#out + 1] = by_key[key]
    end
    return by_key[key]
  end

  for dirname, type in fs.dir(dir()) do
    local project = type == "directory" and decode(dirname)
    if project ~= nil then
      for file, ftype in fs.dir(fs.joinpath(dir(), dirname)) do
        if ftype == "file" and file:sub(-4) == ".vim" then
          local s = get(project, file:sub(1, -5))
          local stat = uv.fs_stat(s.file)
          s.saved, s.mtime = true, stat and stat.mtime.sec
        end
      end
    end
  end

  local pids = {}
  for file in fs.dir(rundir()) do
    if file:sub(-5) == ".json" then
      local path = fs.joinpath(rundir(), file)
      local sock = path:sub(1, -6)
      local ok, st = pcall(vim.json.decode, table.concat(fn.readfile(path)))
      if ok and type(st) == "table" and st.name and alive(sock) then
        local s = get(st.project, st.name)
        s.server, s.cwd, s.active, s.pid = true, st.cwd, st.active, st.pid
        pids[st.pid] = true
      else -- stale
        os.remove(path)
        os.remove(sock)
      end
    end
  end

  local cur = M.current()
  for _, s in ipairs(out) do
    s.current = cur and s.project == cur.project and s.name == cur.name or nil
    s.missing = s.project and not s.server and fn.isdirectory(s.project) == 0 or nil
  end
  if cur and not by_key[(cur.project or "") .. "\0" .. cur.name] then
    -- Not on disk yet, e.g. while being adopted
    local s = get(cur.project, cur.name)
    s.current, s.server = true, true
  end
  return vim.list_extend(out, plain_servers(pids))
end

--- ssh://host for each Host in ~/.ssh/config, like :connect offers (Nvim
--- 0.13+, see :help remote-ssh). Not servers: kept out of list().
---@return sessman.Entry[]
function M.hosts()
  -- :connect ssh:// is Nvim 0.13+; 0.12's get_hosts() errors without a config
  if fn.has("nvim-0.13") == 0 then
    return {}
  end
  local ok, hosts = pcall(function()
    return require("vim.net._ssh").get_hosts()
  end)
  return vim.tbl_map(function(h)
    return { plain = true, host = true, name = "ssh://" .. h, sock = "ssh://" .. h }
  end, ok and type(hosts) == "table" and hosts or {})
end

--- The project you are in.
---@return string
function M.here()
  return root(fs.normalize(fn.getcwd()))
end

--- The project an entry is listed under (a plain nvim's is its directory's).
---@return string|false
function M.project_of(s)
  if not s.plain then
    return s.project
  end
  return s.name:sub(1, 1) == "/" and root(s.name) or s.name
end

--- ~/full/path:name, as the list and the picker show it.
---@return string
function M.display(s)
  if s.ssh or s.host then
    return s.name
  end
  local project = M.project_of(s)
  return (project and fn.fnamemodify(project, ":~") or "global") .. ":" .. (s.plain and "(no session)" or s.name)
end

--- "global", the directory name, or ~/path when directory names clash.
local function project_label(project, sessions)
  if not project then
    return "global"
  end
  local base = fs.basename(project)
  for _, o in ipairs(sessions) do
    if o.project and o.project ~= project and fs.basename(o.project) == base then
      base = nil
      break
    end
  end
  return (base and base ~= "global") and base or fn.fnamemodify(project, ":~")
end

--- The shortest :Session target for s: its name in the project you are in,
--- else project:name.
function M.label(s, here, sessions)
  return s.project == here and s.name or (project_label(s.project, sessions) .. ":" .. s.name)
end

--- Resolve "name" or "project:name" to a session, possibly a new one.
---@return sessman.Entry?
---@return string? error
function M.resolve(target, sessions)
  local proj, name = target:match("^(.*):([^:]+)$")
  local function find(project, n)
    for _, s in ipairs(sessions) do
      if not s.plain and s.project == project and s.name == n then
        return s
      end
    end
  end

  if not proj then
    if target:find("/") then
      return nil, ("'%s': write {project}:{name}, e.g. ~/papers/thesis:writing"):format(target)
    end
    local here = M.here()
    return find(here, target) or find(false, target) or M.session(here, target)
  elseif proj == "" then
    return nil, "missing project before ':' (global sessions: global:" .. name .. ")"
  elseif proj == "global" then
    return find(false, name) or M.session(false, name)
  elseif proj:find("/") or proj:find("^~") or proj == "." or proj == ".." then
    local path = abspath(proj)
    local found = find(path, name)
    if not found and fn.isdirectory(path) == 0 then
      return nil, "not a directory: " .. path -- (a saved session's gone folder: open says so)
    end
    return found or M.session(path, name)
  end

  -- A directory name: a project that has sessions, else a relative path
  local matches = {}
  for _, s in ipairs(sessions) do
    if s.project and not s.plain and fs.basename(s.project) == proj then
      matches[s.project] = true
    end
  end
  local projects = vim.tbl_keys(matches)
  if #projects > 1 then
    return nil, "ambiguous project '" .. proj .. "', use its path"
  elseif #projects == 1 then
    return find(projects[1], name) or M.session(projects[1], name)
  elseif fn.isdirectory(proj) == 1 then
    return find(abspath(proj), name) or M.session(abspath(proj), name)
  end
  return nil, "unknown project: " .. proj
end

local subcommands = { "open", "new", "save", "stop", "delete" }
-- Older names of open: still work, not offered
local aliases = { connect = "open", load = "open" }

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
  local sub = aliases[words[1]] or words[1]
  if position > 2 or (position == 2 and not vim.tbl_contains(subcommands, sub)) then
    return {}
  elseif sub == "new" and position == 2 then
    return fn.getcompletion(arglead, "dir")
  end

  -- Only what the subcommand can act on; first, :Session {name} opens
  local wanted = ({
    stop = function(s)
      return s.server
    end,
    delete = function(s)
      return s.saved
    end,
    save = function(s)
      return s.saved
    end,
  })[sub] or function(s)
    return not s.current
  end

  local sessions = M.list()
  local here = M.here()
  local items = {}
  for _, s in ipairs(sessions) do
    if not s.plain and wanted(s) then
      items[#items + 1] = M.label(s, here, sessions)
    end
  end
  table.sort(items)
  if position == 1 or sub == "open" then
    table.insert(items, 1, "-")
    for _, h in ipairs(M.hosts()) do
      items[#items + 1] = h.name
    end
  end
  if position == 1 then
    items = vim.list_extend(vim.deepcopy(subcommands), items)
  end
  return filter(items, arglead)
end

--- :Session and :S
function M.command(o)
  local args = o.fargs
  local sub, target = args[1], args[2]
  if not sub then
    return require("sessman.buffer").open(o.mods)
  end
  sub = aliases[sub] or sub
  if not vim.tbl_contains(subcommands, sub) then
    -- :Session {name}: open it (a session named like a subcommand: :Session open {name})
    if #args > 1 then
      return err(("unknown subcommand '%s' (%s)"):format(args[1], table.concat(subcommands, ", ")))
    end
    return M.go(sub, { bang = o.bang })
  elseif #args > 2 then
    return err("too many arguments")
  end

  local function need_target()
    if not target then
      err(("argument required: :Session %s {session}"):format(sub))
    end
    return target
  end
  local function find(t)
    local s, msg = M.resolve(t, M.list())
    if not s then
      err(msg)
    elseif not (s.server or s.saved) then
      err("no session " .. t)
      s = nil
    end
    return s
  end

  if sub == "open" then
    return M.go(target, { bang = o.bang })
  elseif sub == "new" then
    return need_target() and M.new(target)
  elseif sub == "save" then
    return M.save(target, { bang = o.bang })
  elseif sub == "stop" and o.range == 2 and not target then
    -- :%S stop: every other server, like :%detach spares this UI
    local others = vim.tbl_filter(function(x)
      return x.server and not x.current
    end, M.list())
    if #others == 0 then
      return err("no other session is open")
    end
    return M.stop(others)
  elseif sub == "stop" then
    local s
    if target then
      s = find(target)
    else
      s = vim.iter(M.list()):find(function(x)
        return x.current
      end)
    end
    return s and M.stop(s)
  elseif sub == "delete" then
    local s = need_target() and find(target)
    return s and M.delete(s)
  end
end

--- The server with a session left most recently, other than this one.
---@return sessman.Entry?
function M.previous(sessions)
  local best
  for _, s in ipairs(sessions or M.list()) do
    if s.server and not s.current and not s.plain and (not best or (s.active or 0) > (best.active or 0)) then
      best = s
    end
  end
  return best
end

--- A shell at its prompt: the 'shell' program, with no child processes.
local function idle_shell(buf)
  local pid = fn.jobpid(vim.bo[buf].channel)
  local proc = api.nvim_get_proc(pid)
  return proc ~= nil
    and proc.name == fs.basename(vim.o.shell:match("^%S+"))
    and #api.nvim_get_proc_children(pid) == 0
end

--- Whether this plain nvim loses nothing if stopped when we leave it: no
--- unsaved changes, no terminal running a program (except `ignore`d ones, a
--- picker's).
local function disposable(ignore)
  if vim.g.sessman_session or #api.nvim_list_uis() > 1 then
    return false
  end
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if vim.bo[buf].modified then
      return false
    end
    if
      vim.bo[buf].buftype == "terminal"
      and not (ignore and ignore[buf])
      and fn.jobwait({ vim.bo[buf].channel }, 0)[1] == -1
      and not idle_shell(buf)
    then
      return false
    end
  end
  return true
end

--- Remove sessman's buffers: they'd stay behind in the server we leave, and
--- :mksession would record them. Deleting a buffer closes its windows, or
--- shows another buffer in a last window.
local function remove_own_buffers()
  for _, buf in ipairs(api.nvim_list_bufs()) do
    local name = api.nvim_buf_get_name(buf)
    if name == "sessman://sessions" or name == "sessman://excluded" then
      pcall(api.nvim_buf_delete, buf, { force = true })
    end
  end
end

--- Move this UI to another server (:connect! stops the one we leave).
--- Replaced in tests.
function M.connect_ui(addr, stop_old)
  remove_own_buffers()
  local ok, e = pcall(vim.cmd.connect, { args = { addr }, bang = stop_old, magic = { file = false } })
  if not ok then
    err(tostring(e):gsub("^Vim:", ""))
  end
end

--- Whether servers can get their own systemd scope (g:sessman_scope, default
--- true): then they don't belong to the terminal's cgroup, and survive it
--- being killed, e.g. a terminal emulator run as a systemd service crashing.
local scope_ok
local function scope_available()
  if vim.g.sessman_scope == false or fn.has("linux") == 0 then
    return false
  end
  if scope_ok == nil then
    scope_ok = fn.executable("systemd-run") == 1
      and vim.system({ "systemd-run", "--user", "--scope", "--quiet", "--collect", "true" }):wait(2000).code == 0
  end
  return scope_ok
end

--- A unit name for session s's scope (unique: a stopped scope may linger).
local function unit_name(s)
  return ("sessman-%s-%d.scope"):format(fs.basename(s.sock), uv.hrtime() % 1e9)
end

--- Move this process and its children into a scope of their own, unless it
--- is in one already (a server spawned by sessman). Asynchronous.
local function adopt_scope(s)
  local f = io.open("/proc/self/cgroup")
  if not f then
    return
  end
  local cgroup = f:read("*a") or ""
  f:close()
  if cgroup:find("/sessman-", 1, true) or fn.executable("busctl") == 0 or not scope_available() then
    return
  end
  local pids = { fn.getpid() }
  local function children(pid)
    for _, c in ipairs(api.nvim_get_proc_children(pid)) do
      pids[#pids + 1] = c
      children(c)
    end
  end
  children(fn.getpid())
  local cmd = {
    "busctl", "--user", "call", "org.freedesktop.systemd1", "/org/freedesktop/systemd1",
    "org.freedesktop.systemd1.Manager", "StartTransientUnit", "ssa(sv)a(sa(sv))",
    unit_name(s), "fail", "2", "PIDs", "au", tostring(#pids),
  }
  for _, pid in ipairs(pids) do
    cmd[#cmd + 1] = tostring(pid)
  end
  vim.list_extend(cmd, { "CollectMode", "s", "inactive-or-failed", "0" })
  vim.system(cmd)
end

--- Source this server's session file (spawn()'s -c). Like :source it goes on
--- after an error; the last error is kept in g:sessman_load_error, shown when
--- a UI connects, and stops autosave from overwriting the file.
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

---@return boolean ok
local function spawn(s)
  fn.mkdir(rundir(), "p")
  os.remove(s.sock) -- stale, if any

  local ident = ("lua vim.g.sessman_session={project=%s,name=%q}"):format(
    s.project and ("%q"):format(s.project) or "false",
    s.name
  )
  -- Session files size windows relative to the screen: use the UI's size,
  -- not the headless 80x24
  local size = ("set columns=%d lines=%d"):format(vim.o.columns, vim.o.lines)
  local cmd = { vim.v.progpath, "--headless", "--listen", s.sock, "--cmd", ident, "--cmd", size }
  if s.saved then
    if uv.fs_stat(s.shada) then
      vim.list_extend(cmd, { "-i", s.shada })
    end
    vim.list_extend(cmd, { "-c", "lua require('sessman').load_file()" })
  end
  vim.list_extend(cmd, { "-c", "lua require('sessman').serve()" })
  if scope_available() then
    cmd = vim.list_extend({ "systemd-run", "--user", "--scope", "--quiet", "--collect", "--unit=" .. unit_name(s), "--" }, cmd)
  end

  local cwd = fn.getcwd()
  if s.project and not (cwd == s.project or vim.startswith(cwd, s.project .. "/")) then
    cwd = fn.isdirectory(s.project) == 1 and s.project or cwd
  end

  -- Ready once serve() wrote the status file, after sourcing the session
  local job = fn.jobstart(cmd, { detach = true, cwd = cwd, stdin = "null" })
  if job <= 0 or not vim.wait(5000, function()
    return uv.fs_stat(s.sock .. ".json") ~= nil
  end, 10) then
    err("failed to start " .. s.name)
    return false
  end
  return true
end

--- Connect to the server that has s, starting one (from its file, if any).
---@param opts? { ignore?: table<integer, true> } See disposable()
function M.open(s, opts)
  local ignore = opts and opts.ignore
  if s.current then
    return
  elseif not s.plain and not valid(s.name) then
    return err("invalid session name: " .. s.name)
  elseif s.missing then
    return err(("the folder of %s is gone: %s (moved or renamed?)"):format(s.name, fn.fnamemodify(s.project, ":~")))
  end
  if s.server or s.host or spawn(s) then
    -- Never :connect! to ssh:// (E477): the local server owns the tunnel
    M.connect_ui(s.sock, not s.host and disposable(ignore))
  end
end

--- How the picker shows an entry: its name, aligned, then its project and
--- whether it is open.
local function picker_format(items)
  local function name(s)
    return (s.ssh or s.host) and s.name or s.plain and "(unnamed)" or s.name
  end
  local nw, pw = 0, 0
  local function project(s)
    local p = M.project_of(s)
    return p and fn.fnamemodify(p, ":~") or "global"
  end
  for _, s in ipairs(items) do
    if not (s.ssh or s.host) then
      nw = math.max(nw, fn.strdisplaywidth(name(s)))
      pw = math.max(pw, fn.strdisplaywidth(project(s)))
    end
  end
  return function(s)
    if s.ssh or s.host then
      return name(s)
    end
    local line = name(s) .. (" "):rep(nw - fn.strdisplaywidth(name(s)) + 3) .. project(s)
    if s.server and not s.plain then -- (an unnamed nvim is always open)
      line = line .. (" "):rep(pw - fn.strdisplaywidth(project(s)) + 3) .. "open"
    end
    return line
  end
end

--- vim.ui.select a session to open: the open ones first (the most recently
--- left first: where `:Session -` goes), then the saved ones by last save,
--- then unnamed nvims and ssh hosts.
local function pick()
  local items = vim.tbl_filter(function(s)
    return not s.current
  end, M.list())
  local hosts = M.hosts()
  if #items + #hosts == 0 then
    return err("no other session")
  end
  local function key(s)
    return { s.plain and 2 or s.server and 0 or 1, -(s.active or s.mtime or 0), M.display(s) }
  end
  table.sort(items, function(a, b)
    local ka, kb = key(a), key(b)
    for i = 1, #ka do
      if ka[i] ~= kb[i] then
        return ka[i] < kb[i]
      end
    end
    return false
  end)
  vim.list_extend(items, hosts)

  -- A picker's own terminal (fzf-lua) is still running when it calls back:
  -- it mustn't keep this nvim alive
  local before = {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    before[buf] = vim.bo[buf].buftype == "terminal" or nil
  end

  vim.ui.select(items, { prompt = "Session ", format_item = picker_format(items) }, function(s)
    if not s then
      return
    end
    local ignore = {}
    for _, buf in ipairs(api.nvim_list_bufs()) do
      ignore[buf] = vim.bo[buf].buftype == "terminal" and not before[buf] or nil
    end
    vim.schedule(function() -- after the picker closed
      M.open(s, { ignore = ignore })
    end)
  end)
end

--- Go to session `target`: to it if it's open, else load it from its file,
--- else (after asking, unless `bang`) create it. "-": the session left most
--- recently. Without a target, pick one.
---@param target? string
---@param opts? { bang?: boolean }
function M.go(target, opts)
  if not target then
    return pick()
  elseif target:match("^ssh://") then
    -- Never :connect! to ssh:// (E477): the local server owns the tunnel
    return M.connect_ui(target, false)
  end
  local sessions = M.list()
  local s, msg
  if target == "-" then
    s, msg = M.previous(sessions), "no previous session"
  else
    s, msg = M.resolve(target, sessions)
  end
  if not s then
    return err(msg)
  elseif s.current then
    return api.nvim_echo({ { "Already in session " .. s.name } }, false, {})
  elseif not (s.server or s.saved) then
    local where = s.project and fn.fnamemodify(s.project, ":~") or "global"
    if not (opts and opts.bang) and not yes(("Create session %s in %s?"):format(s.name, where)) then
      return
    end
  end
  M.open(s)
end

-- The older commands
M.connect, M.load = M.go, M.go

--- Create session `target` and go there (to it, if it exists already).
function M.new(target)
  return M.go(target, { bang = true })
end

local saving = false
-- Quitting: saved once, at VimLeavePre, while its terminals still run (a UI
-- that leaves later would save them stopped)
local leaving = false

--- Make this server serve its session: listen on the session's socket and
--- keep its status file.
function M.serve()
  local s = M.current()
  if not s then
    return
  end
  fn.mkdir(rundir(), "p")
  if not vim.tbl_contains(fn.serverlist(), s.sock) then
    fn.serverstart(s.sock)
  end

  local status, active = s.sock .. ".json", os.time()
  local function write()
    local f = io.open(status, "w")
    if f then
      f:write(vim.json.encode({ project = s.project, name = s.name, cwd = fn.getcwd(), pid = fn.getpid(), active = active }))
      f:close()
    end
  end
  write()

  -- A plain nvim made a session exits with its terminal unless its UIs are
  -- detachable (Nvim 0.13+); spawned servers survive anyway
  local function detachable()
    if #api.nvim_list_uis() > 0 then
      pcall(vim.cmd, "silent detach!")
    end
  end
  detachable()
  -- ...and with its terminal's cgroup, if that is killed (a crashed terminal
  -- emulator run as a systemd service takes everything it started along)
  adopt_scope(s)

  local function report()
    local e = vim.g.sessman_load_error
    if e and #api.nvim_list_uis() > 0 then
      vim.schedule(function()
        api.nvim_echo({
          { ("sessman: loading %s failed: %s\n"):format(s.name, e), "ErrorMsg" },
          { "Autosave is off for this session until you :Session save it." },
        }, true, {})
      end)
    end
  end

  local group = api.nvim_create_augroup("sessman_session", { clear = true })
  api.nvim_create_autocmd({ "UIEnter", "UILeave" }, {
    group = group,
    callback = function(ev)
      active = os.time()
      write()
      if ev.event == "UIEnter" then
        detachable()
        report()
      else
        M.autosave()
      end
    end,
  })
  api.nvim_create_autocmd("DirChanged", { group = group, callback = write })
  api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      os.remove(status)
      pcall(M.autosave)
      leaving = true
    end,
  })

  -- Autosave (g:sessman_autosave): soon after the layout or buffer list
  -- changes, and when a UI leaves or the server quits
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

--- :mksession without the excluded buffers: no :badd, and their windows show
--- "sessman://excluded", which closes itself on restore (buffer.lua).
--- Terminals are recorded beside the file instead (terminal.lua). With
--- `keep_own`, sessman's buffers are treated as excluded rather than removed.
---@param file string
---@param keep_own? boolean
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

local function mksession(file, keep_own)
  local skip = excluded()
  if keep_own then
    for _, buf in ipairs(api.nvim_list_bufs()) do
      local name = api.nvim_buf_get_name(buf)
      if name == "sessman://sessions" or name == "sessman://excluded" then
        skip[buf] = true
      end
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

--- Save the current session; in a plain nvim, `name` makes it a session.
--- `auto`: an autosave (silent, leaves sessman's buffers open).
---@param name? string
---@param opts? { bang?: boolean, shada?: boolean, auto?: boolean }
function M.save(name, opts)
  opts = opts or {}
  local s = M.current()
  local saved_as -- the session this one was, when saved under another name

  if s and name and not opts.auto then
    -- Another name (not just this one, written as project:name): save as,
    -- like :saveas; the old session file stays
    local target, msg = M.resolve(name, M.list())
    if not target then
      return err(msg)
    elseif not (target.project == s.project and target.name == s.name) then
      if not valid(target.name) then
        return err("invalid session name: " .. target.name)
      elseif target.server then
        return err(target.name .. " is open in another nvim")
      elseif target.saved and not opts.bang then
        return err(target.name .. " exists (add ! to override)")
      end
      -- Its own ShaDa goes along
      opts.shada = opts.shada or (vim.o.shadafile ~= "" and abspath(vim.o.shadafile) == s.shada)
      pcall(fn.serverstop, s.sock)
      os.remove(s.sock .. ".json")
      saved_as = s
      s = target
      vim.g.sessman_session = { project = s.project, name = s.name }
      M.serve()
    end
  elseif not s then
    if not name then
      return err("argument required: a name for this session")
    end
    local target, msg = M.resolve(name, M.list())
    if not target then
      return err(msg)
    elseif not valid(target.name) then
      return err("invalid session name: " .. target.name)
    elseif target.server then
      return err(target.name .. " is open in another nvim")
    elseif target.saved and not opts.bang then
      return err(target.name .. " exists (add ! to override)")
    end
    s = target
    vim.g.sessman_session = { project = s.project, name = s.name }
    M.serve()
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
  local s = M.current()
  if
    leaving
    or not vim.g.sessman_autosave
    or not s
    or vim.g.SessionLoad
    or vim.g.sessman_load_error
    or not uv.fs_stat(s.file)
    or fn.mode():match("^[cr]")
  then
    return
  end
  local ok, e = pcall(M.save, nil, { auto = true })
  if not ok then
    err("autosave failed: " .. tostring(e))
  end
end

--- Run Lua in another server: scheduled there, or with `wait`, evaluated and
--- its result returned. False if the server can't be reached.
local function remote(addr, code, wait)
  local ok, chan = pcall(fn.sockconnect, "pipe", addr, { rpc = true })
  if not ok or chan <= 0 then
    return false
  end
  local _, result =
    pcall(vim.rpcrequest, chan, "nvim_exec_lua", wait and code or ("vim.schedule(function() " .. code .. " end)"), {})
  fn.chanclose(chan)
  return not wait or result
end

local UNSAVED = "return vim.iter(vim.api.nvim_list_bufs()):any(function(b) return vim.bo[b].modified end)"

--- Ask another server to save its session.
---@param opts? { shada?: boolean }
function M.save_remote(s, opts)
  remote(s.sock, ("require('sessman').save(nil, { shada = %s })"):format(opts and opts.shada and "true" or "false"))
end

--- One session or a list of them, the current one last (acting on it may
--- move us away or quit).
local function batch(s)
  local out, cur = {}, nil
  for _, x in ipairs(s.sock and { s } or s) do
    if x.current then
      cur = x
    else
      out[#out + 1] = x
    end
  end
  out[#out + 1] = cur
  return out
end

--- Stop servers (one entry or a list); session files stay. Stopping this one
--- moves the UI to the previous server (opening the list there if `list`),
--- or quits.
---@param force? boolean Don't ask
---@param list? boolean
function M.stop(s, force, list)
  local all = vim.tbl_filter(function(x)
    return x.server
  end, batch(s))
  if #all == 0 then
    return
  end
  if not force then
    local unsaved = vim.tbl_filter(function(x)
      if x.current then
        return load(UNSAVED)()
      end
      return remote(x.sock, UNSAVED, true) == true
    end, all)
    local question
    if #all == 1 then
      question = #unsaved > 0 and (all[1].name .. " has unsaved changes. Stop anyway?") or ("Stop " .. all[1].name .. "?")
    else
      question = ("Stop %d servers?"):format(#all)
      if #unsaved > 0 then
        local names = table.concat(vim.tbl_map(M.display, unsaved), ", ")
        question = question .. " " .. names .. (#unsaved == 1 and " has" or " have") .. " unsaved changes"
      end
    end
    if not yes(question) then
      return
    end
  end
  for _, x in ipairs(all) do
    if x.current then
      local prev = M.previous()
      if prev then
        if list then
          remote(prev.sock, "require('sessman.buffer').open('')")
        end
        M.connect_ui(prev.sock, false)
      end
      vim.cmd("qall!")
    elseif remote(x.sock, "vim.cmd('qall!')") then
      vim.wait(2000, function()
        return not uv.fs_stat(x.sock)
      end, 10)
    end
  end
end

--- Delete sessions (one entry or a list), stopping their servers.
function M.delete(s)
  local all = vim.tbl_filter(function(x)
    return not x.plain
  end, batch(s))
  if #all == 0 then
    return err("not a session: nothing to delete")
  elseif not yes(#all == 1 and ("Delete session " .. all[1].name .. "?") or ("Delete %d sessions?"):format(#all)) then
    return
  end
  for _, x in ipairs(all) do
    -- It writes its ShaDa when it quits: point it back to the global one, or
    -- the deleted file comes back
    if x.current then
      vim.o.shadafile = ""
    elseif x.server then
      remote(x.sock, "vim.o.shadafile = ''")
    end
    os.remove(x.file)
    os.remove(x.shada)
    require("sessman.terminal").remove(x.file)
    fn.delete(fs.dirname(x.file), "d") -- only if empty
  end
  M.stop(all, true)
end

return M
