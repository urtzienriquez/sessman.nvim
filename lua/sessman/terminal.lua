--- Terminals in session files.
---
--- :mksession can't bring a terminal back: it re-runs a term:// buffer's first
--- command where it started, and a renamed one (a REPL) not at all. So sessman
--- records terminals itself. While the session file is written, a placeholder
--- buffer "sessman://terminal/{id}" stands in for each terminal (in its windows,
--- and as a listed buffer); beside the session file, {name}.terminals.json says
--- what to run in each placeholder and {name}.terminals/ holds their scrollback.
--- On SessionLoadPost (plugin/sessman.lua) the placeholders become terminals.
---
--- A plugin restores its own terminals by setting b:sessman_restore to Lua code,
--- run with `ctx` in scope (see :help sessman-terminals):
---   ctx.buf    the placeholder buffer (shown in the terminal's windows)
---   ctx.cwd    the directory the terminal's program was in
---   ctx.name   the terminal buffer's name when saved
---   ctx.start(cmd, opts?) runs cmd (string or list) in ctx.buf, after the saved
---              scrollback; opts are jobstart()'s. Returns the job id.

local M = {}

local api, fn, fs, uv = vim.api, vim.fn, vim.fs, vim.uv

M.prefix = "sessman://terminal/"

--- Scrollback lines kept per terminal (g:sessman_scrollback, 0 to keep none).
local function max_lines()
  local n = vim.g.sessman_scrollback
  return type(n) == "number" and n >= 0 and math.floor(n) or 2000
end

--- The sidecar paths of a session file.
---@param file string
---@return string json
---@return string dir
function M.sidecar(file)
  local base = file:gsub("%.vim$", "")
  return base .. ".terminals.json", base .. ".terminals"
end

--- Remove a session's sidecar files.
---@param file string
function M.remove(file)
  local json, dir = M.sidecar(file)
  os.remove(json)
  fn.delete(dir, "rf")
end

local function readfile(path)
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local data = f:read("*a")
  f:close()
  return data
end

--- The running job of a terminal buffer, if any.
---@return integer? pid
local function job_pid(buf)
  local chan = vim.bo[buf].channel
  if chan > 0 and fn.jobwait({ chan }, 0)[1] == -1 then
    local ok, pid = pcall(fn.jobpid, chan)
    return ok and pid > 0 and pid or nil
  end
end

--- A process's command line.
---@return string[]?
local function argv_of(pid)
  local cmdline = readfile("/proc/" .. pid .. "/cmdline")
  if not cmdline or cmdline == "" then
    return nil
  end
  local argv = vim.split(cmdline, "\0", { plain = true })
  if argv[#argv] == "" then
    argv[#argv] = nil
  end
  return #argv > 0 and argv or nil
end

--- A process's process group, and the foreground process group of its
--- terminal (/proc/{pid}/stat).
---@return integer? pgrp
---@return integer? tpgid
local function groups_of(pid)
  local stat = readfile("/proc/" .. pid .. "/stat")
  local rest = stat and stat:match("%) (.*)$") -- (after the command name, which may hold spaces)
  if not rest then
    return nil
  end
  local f = vim.split(rest, " ", { plain = true })
  return tonumber(f[3]), tonumber(f[6])
end

--- What runs in the foreground of the job `pid`'s terminal when that isn't the
--- job itself, e.g. htop started from a shell: the command lines of its
--- processes (a pipeline has several), oldest first.
---@param shell string[] The job's command line
---@return string[][]?
local function foreground_of(pid, shell)
  local pgrp, tpgid = groups_of(pid)
  if not tpgid or tpgid <= 0 or tpgid == pgrp then
    return nil
  end
  local procs = {}
  local function walk(p)
    for _, child in ipairs(api.nvim_get_proc_children(p)) do
      if select(1, groups_of(child)) == tpgid then
        procs[#procs + 1] = child
      end
      walk(child)
    end
  end
  walk(pid)
  table.sort(procs)
  local out = {}
  for _, p in ipairs(procs) do
    local argv = argv_of(p)
    -- (a pipeline's subshells show as the shell itself: only real programs)
    if argv and not vim.deep_equal(argv, shell) then
      out[#out + 1] = argv
    end
  end
  return #out > 0 and out or nil
end

--- What a terminal runs and where: its process's command line and working
--- directory (so a shell comes back where you cd'd to), else what its term://
--- name says; and the program in its foreground, if not the job itself.
---@return string|string[]? cmd
---@return string? cwd
---@return string[][]? foreground
local function command_of(buf)
  local pid = job_pid(buf)
  if pid then
    local argv = argv_of(pid)
    if argv then
      return argv, uv.fs_readlink("/proc/" .. pid .. "/cwd"), foreground_of(pid, argv)
    end
  end
  local cwd, cmd = api.nvim_buf_get_name(buf):match("^term://(.-)//%d+:(.+)$")
  if cmd then
    return cmd, cwd and fs.normalize(fn.expand(cwd)) or nil
  end
end

--- The terminal's text, without the blank rows below the last output.
local function scrollback(buf)
  local n = max_lines()
  if n == 0 then
    return {}
  end
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  while #lines > 0 and lines[#lines]:match("^%s*$") do
    lines[#lines] = nil
  end
  if #lines > n then
    lines = { unpack(lines, #lines - n + 1) }
  end
  return lines
end

--- Terminals worth recording: shown in an editor window (not a floating one),
--- or listed. Skips `skip`ped buffers (g:sessman_exclude).
---@param skip table<integer, true>
---@return integer[]
local function terminals(skip)
  local out, seen = {}, {}
  local function add(buf)
    if not seen[buf] and not skip[buf] and vim.bo[buf].buftype == "terminal" then
      seen[buf] = true
      out[#out + 1] = buf
    end
  end
  for _, win in ipairs(api.nvim_list_wins()) do
    if api.nvim_win_get_config(win).relative == "" then
      add(api.nvim_win_get_buf(win))
    end
  end
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if vim.bo[buf].buflisted then
      add(buf)
    end
  end
  return out
end

---@class sessman.TerminalEntry
---@field id integer
---@field name string
---@field listed boolean
---@field cwd? string
---@field cmd? string|string[]
---@field foreground? string[][] What ran in its foreground (see foreground_of)
---@field restore? string Lua from b:sessman_restore

---@class sessman.Prepared
---@field entries sessman.TerminalEntry[]
---@field scrollback table<integer, string[]>
---@field swapped table<integer, integer> window -> terminal buffer
---@field placeholders integer[]
---@field unlisted integer[]

--- Swap terminals out for placeholders before :mksession.
---@param skip table<integer, true>
---@return sessman.Prepared
function M.prepare(skip)
  local p = { entries = {}, scrollback = {}, swapped = {}, placeholders = {}, unlisted = {} }
  local placeholder = {}
  for i, buf in ipairs(terminals(skip)) do
    local cmd, cwd, foreground = command_of(buf)
    local hook = vim.b[buf].sessman_restore
    hook = type(hook) == "string" and hook ~= "" and hook or nil
    if cmd or hook then
      local entry = {
        id = i,
        name = api.nvim_buf_get_name(buf),
        listed = vim.bo[buf].buflisted,
        cwd = cwd,
        cmd = cmd,
        foreground = foreground,
        restore = hook,
      }
      p.entries[#p.entries + 1] = entry
      -- With a program in the foreground the screen is that program's (htop's),
      -- not the shell's scrollback: it starts again instead
      p.scrollback[i] = not foreground and scrollback(buf) or {}
      local ph = api.nvim_create_buf(entry.listed, false)
      api.nvim_buf_set_name(ph, M.prefix .. i)
      p.placeholders[#p.placeholders + 1] = ph
      placeholder[buf] = ph
      if entry.listed then
        vim.bo[buf].buflisted = false
        p.unlisted[#p.unlisted + 1] = buf
      end
    end
  end
  for _, win in ipairs(api.nvim_list_wins()) do
    local buf = api.nvim_win_get_buf(win)
    if placeholder[buf] then
      p.swapped[win] = buf
      api.nvim_win_set_buf(win, placeholder[buf])
    end
  end
  return p
end

--- Undo prepare() after :mksession.
---@param p sessman.Prepared
function M.unprepare(p)
  for win, buf in pairs(p.swapped) do
    if api.nvim_win_is_valid(win) and api.nvim_buf_is_valid(buf) then
      api.nvim_win_set_buf(win, buf)
    end
  end
  for _, buf in ipairs(p.unlisted) do
    if api.nvim_buf_is_valid(buf) then
      vim.bo[buf].buflisted = true
    end
  end
  for _, ph in ipairs(p.placeholders) do
    pcall(api.nvim_buf_delete, ph, { force = true })
  end
end

--- Write the sidecar for session `file` (or remove it: no terminals).
---@param file string
---@param p sessman.Prepared
function M.write(file, p)
  M.remove(file)
  if #p.entries == 0 then
    return
  end
  local json, dir = M.sidecar(file)
  for _, entry in ipairs(p.entries) do
    local lines = p.scrollback[entry.id]
    if lines and #lines > 0 then
      fn.mkdir(dir, "p")
      fn.writefile(lines, fs.joinpath(dir, entry.id .. ".txt"))
    end
  end
  fn.writefile({ vim.json.encode({ version = 1, terminals = p.entries }) }, json)
end

--- Programs that run again on their own when their terminal is restored
--- (g:sessman_programs): others are typed at the prompt, for you to run.
M.programs = {
  "htop", "btop", "top", "atop", "nvtop", "glances",
  "less", "more", "most", "man", "tail", "watch", "journalctl",
  "ssh", "mosh",
  "vi", "vim", "nvim", "nano", "emacs",
  "lazygit", "tig", "ranger", "nnn", "lf", "yazi", "mc",
  "python", "python3", "ipython", "R", "radian", "julia", "node", "lua", "ghci", "irb",
  "psql", "sqlite3", "bc",
}

local function allowed(argv)
  local list = vim.g.sessman_programs
  list = type(list) == "table" and list or M.programs
  local name = fs.basename(argv[1] or "")
  for _, p in ipairs(list) do
    if p == name or p == name:gsub("[%d%.]+$", "") then
      return true
    end
  end
  return false
end

--- A command line as typed at a shell prompt.
local function quote(argv)
  return table.concat(
    vim.tbl_map(function(a)
      return a:match("^[%w%._/:=@%%+,-]+$") and a or ("'" .. a:gsub("'", [['\'']]) .. "'")
    end, argv),
    " "
  )
end

--- Type what ran in the foreground into the restored shell `job`: run it if
--- every program is allowed, else leave it at the prompt.
---@param job integer
---@param foreground string[][]
local function rerun(job, foreground)
  local auto = true
  local parts = {}
  for _, argv in ipairs(foreground) do
    if type(argv) == "table" and #argv > 0 then
      auto = auto and allowed(argv)
      parts[#parts + 1] = quote(argv)
    end
  end
  if #parts > 0 then
    pcall(api.nvim_chan_send, job, table.concat(parts, " | ") .. (auto and "\r" or ""))
  end
end

local SHOW = [[cat -- "$1"; printf '\033[2m── %s ──\033[0m\n' "$2"; shift 2; exec "$@"]]

--- Run `cmd` as a terminal in `buf`, after printing `history` (a file).
---@param buf integer
---@param cmd string|string[]
---@param cwd? string
---@param history? string
---@param opts? table jobstart() options
---@return integer job
local function start(buf, cmd, cwd, history, opts)
  local argv = type(cmd) == "table" and cmd or { vim.o.shell, vim.o.shellcmdflag, cmd }
  if history then
    argv = vim.list_extend({ "sh", "-c", SHOW, "sessman", history, "restored " .. os.date("%Y-%m-%d %H:%M") }, argv)
  end
  local o = vim.tbl_extend("force", opts or {}, {
    term = true,
    cwd = (cwd and fn.isdirectory(cwd) == 1) and cwd or fn.getcwd(),
  })
  local function run()
    vim.bo[buf].buftype = ""
    vim.bo[buf].modified = false
    return fn.jobstart(argv, o)
  end
  -- In a window that shows it: TermOpen's window settings (e.g. 'nonumber')
  -- and the terminal's size are that window's, not a hidden autocmd window's
  local win = fn.win_findbuf(buf)[1]
  local job = win and api.nvim_win_call(win, run) or api.nvim_buf_call(buf, run)
  if job > 0 and history then
    -- Named after the program, not the `sh` that prints the scrollback first
    local pid = fn.jobpid(job)
    local shown = type(cmd) == "table" and table.concat(cmd, " ") or cmd
    local old = api.nvim_buf_get_name(buf)
    pcall(api.nvim_buf_set_name, buf, ("term://%s//%d:%s"):format(fn.fnamemodify(o.cwd, ":~"), pid, shown))
    -- Renaming leaves an unloaded buffer of the old name behind
    local stale = fn.bufnr(old)
    if stale > 0 and stale ~= buf and not api.nvim_buf_is_loaded(stale) then
      pcall(api.nvim_buf_delete, stale, { force = true })
    end
  end
  return job
end

--- Buffers a session file leaves behind for terminals: unloaded buffers named
--- like a terminal (term://..., or a saved terminal's name), e.g. from `balt`.
---@param names table<string, true>
local function wipe_strays(names)
  for _, buf in ipairs(api.nvim_list_bufs()) do
    local name = api.nvim_buf_get_name(buf)
    if
      not api.nvim_buf_is_loaded(buf)
      and vim.bo[buf].buftype ~= "terminal"
      and (name:match("^term://") or names[name])
    then
      pcall(api.nvim_buf_delete, buf, { force = true })
    end
  end
end

local function show_error(buf, msg)
  pcall(function()
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, { "sessman: " .. msg })
    vim.bo[buf].modified = false
  end)
end

--- Turn the placeholders of session `file` into terminals. Errors are shown
--- in the placeholder and returned.
---@param file string
---@return string[] errors
function M.restore(file)
  local json, dir = M.sidecar(file)
  local data = readfile(json)
  if not data then
    return {}
  end
  local ok, decoded = pcall(vim.json.decode, data)
  if not ok or type(decoded) ~= "table" or type(decoded.terminals) ~= "table" then
    return { "unreadable " .. json }
  end

  local names = {}
  for _, entry in ipairs(decoded.terminals) do
    if type(entry.name) == "string" then
      names[entry.name] = true
    end
  end
  wipe_strays(names)

  local errors = {}
  for _, entry in ipairs(decoded.terminals) do
    local id = tonumber(entry.id)
    if id then
      local buf = fn.bufadd(M.prefix .. id)
      fn.bufload(buf)
      vim.bo[buf].buflisted = entry.listed ~= false
      local history = fs.joinpath(dir, id .. ".txt")
      history = uv.fs_stat(history) and history or nil
      local cwd = type(entry.cwd) == "string" and entry.cwd or nil
      local ctx = {
        buf = buf,
        cwd = cwd,
        name = entry.name,
        start = function(cmd, opts)
          return start(buf, cmd, cwd, history, opts)
        end,
      }

      local done, msg = false, nil
      if type(entry.restore) == "string" then
        local chunk, cerr = load(entry.restore, "b:sessman_restore", "t", setmetatable({ ctx = ctx }, { __index = _G }))
        local rok, rerr = false, cerr
        if chunk then
          rok, rerr = pcall(chunk)
        end
        done = rok and vim.bo[buf].buftype == "terminal"
        msg = not rok and ("b:sessman_restore failed: " .. tostring(rerr)) or nil
      end
      if not done and entry.cmd then
        local sok, job = pcall(ctx.start, entry.cmd)
        done = sok and job > 0
        if done and type(entry.foreground) == "table" then
          rerun(job, entry.foreground)
        end
        msg = not done and ("could not run " .. vim.inspect(entry.cmd) .. (sok and "" or (": " .. tostring(job))))
          or msg
      end
      if msg then
        errors[#errors + 1] = msg
        if not done then
          show_error(buf, msg)
        end
      end
    end
  end
  return errors
end

return M
