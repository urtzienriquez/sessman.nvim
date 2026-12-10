--- The :Session buffer, like fugitive's summary buffer.

local M = {}

local api, fn = vim.api, vim.fn

local function uv_stat(path)
  return vim.uv.fs_stat(path) ~= nil
end

M.name = "sessman://sessions"

---@type table<integer, { entries: table<integer, sessman.Entry>, groups: integer[] }>
local state = {}

local function ago(t)
  local d = os.time() - t
  for _, unit in ipairs({ { 86400, "d" }, { 3600, "h" }, { 60, "m" } }) do
    if d >= unit[1] then
      return ("%d%s ago"):format(math.floor(d / unit[1]), unit[2])
    end
  end
  return "just now"
end

--- What's next to an entry: where it stands, in words.
---@param s sessman.Entry
local function details(s)
  local out = {}
  if s.current then
    out[#out + 1] = "here"
  elseif s.server and not s.plain then
    out[#out + 1] = "open"
  end
  if s.plain then
    out[#out + 1] = s.ssh and "detached" or nil
    return table.concat(out, ", ")
  end
  if s.missing then
    out[#out + 1] = "folder gone"
  end
  if not s.saved then
    out[#out + 1] = "not saved"
  elseif not (s.server and vim.g.sessman_autosave) then
    -- (an open session that autosaves is always saved: no time to show)
    out[#out + 1] = ago(s.mtime or os.time())
  end
  if s.server and s.cwd and s.cwd ~= s.project then
    local rel = s.project and vim.fs.relpath(s.project, s.cwd)
    out[#out + 1] = "in " .. (rel and (rel .. "/") or fn.fnamemodify(s.cwd, ":~"))
  end
  return table.concat(out, ", ")
end

local function pad(text, width)
  return text .. (" "):rep(width - fn.strdisplaywidth(text))
end

--- One group per project, with its sessions (the project you are in first,
--- "global" last), then "Unnamed" (nvims without a session) and "ssh".
---@param buf integer
function M.render(buf)
  local sessman = require("sessman")
  local here = sessman.here()

  local groups, by_title = {}, {}
  local function group(title, rank)
    if not by_title[title] then
      by_title[title] = { title = title, rank = rank, list = {} }
      groups[#groups + 1] = by_title[title]
    end
    return by_title[title]
  end
  local labels = {}
  for _, s in ipairs(sessman.list()) do
    if s.ssh then
      labels[s] = s.name
      table.insert(group("ssh", 5).list, s)
    elseif s.plain then
      local project = sessman.project_of(s)
      labels[s] = fn.fnamemodify(s.cwd or project or "", ":~")
      table.insert(group("Unnamed", 4).list, s)
    else
      labels[s] = s.name
      local title = s.project and fn.fnamemodify(s.project, ":~") or "global"
      table.insert(group(title, s.project == here and 1 or s.project and 2 or 3).list, s)
    end
  end
  for _, h in ipairs(sessman.hosts()) do
    labels[h] = h.name
    table.insert(group("ssh", 5).list, h)
  end
  table.sort(groups, function(a, b)
    if a.rank ~= b.rank then
      return a.rank < b.rank
    end
    return a.title < b.title
  end)

  local cur = sessman.current()
  local session = cur and cur.name or "(unnamed)"
  if cur and vim.g.sessman_autosave and uv_stat(cur.file) then
    session = session .. "  (autosave)"
  end
  local lines = {
    "Session: " .. session,
    "Project: " .. fn.fnamemodify(here, ":~"),
    "Help:    g?",
  }
  local width = 0
  for _, s in pairs(labels) do
    width = math.max(width, fn.strdisplaywidth(s))
  end
  local st = { entries = {}, groups = {} }
  for _, g in ipairs(groups) do
    table.sort(g.list, function(a, b)
      return labels[a] < labels[b]
    end)
    lines[#lines + 1] = ""
    lines[#lines + 1] = g.title
    st.groups[#st.groups + 1] = #lines
    for _, s in ipairs(g.list) do
      lines[#lines + 1] = (("  " .. pad(labels[s], width) .. "  " .. details(s)):gsub("%s+$", ""))
      st.entries[#lines] = s
    end
  end
  state[buf] = st

  local view = fn.winsaveview()
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  if api.nvim_get_current_buf() == buf then
    fn.winrestview(view)
  end
end

--- Move to the next (dir 1) or previous (-1) of the sorted `lnums`.
---@param lnums integer[]
---@param dir 1|-1
local function jump(lnums, dir)
  local cur = fn.line(".")
  for i = dir > 0 and 1 or #lnums, dir > 0 and #lnums or 1, dir do
    if (lnums[i] - cur) * dir > 0 then
      return api.nvim_win_set_cursor(0, { lnums[i], 0 })
    end
  end
end

--- BufReadCmd for sessman://sessions and sessman://excluded.
---@param buf integer
function M.read(buf)
  if api.nvim_buf_get_name(buf) == "sessman://excluded" then
    -- Stands in for an excluded buffer (g:sessman_exclude): once the session
    -- is restored, its window goes away
    vim.bo[buf].buftype, vim.bo[buf].bufhidden, vim.bo[buf].buflisted = "nofile", "wipe", false
    vim.schedule(function()
      pcall(api.nvim_buf_delete, buf, { force = true })
    end)
    return
  end

  local sessman = require("sessman")
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].buflisted = false
  vim.bo[buf].swapfile = false
  M.render(buf)
  vim.bo[buf].filetype = "sessman"

  local win = fn.bufwinid(buf)
  if win ~= -1 then
    vim.wo[win].spell = false
  end

  -- One group per buffer: re-reading it (:edit) mustn't add them again
  local group = api.nvim_create_augroup("sessman_buffer_" .. buf, { clear = true })
  api.nvim_create_autocmd("BufEnter", {
    group = group,
    buffer = buf,
    callback = function()
      M.render(buf)
    end,
  })
  api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = buf,
    once = true,
    callback = function()
      vim.schedule(function()
        pcall(api.nvim_del_augroup_by_id, group)
      end)
    end,
  })
  -- "Project:" follows the working directory
  api.nvim_create_autocmd("DirChanged", {
    group = group,
    callback = function()
      if not api.nvim_buf_is_valid(buf) then
        return true -- deletes this autocmd
      end
      if fn.bufwinid(buf) ~= -1 then
        M.render(buf)
      end
    end,
  })

  local function map(lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, nowait = true, silent = true, desc = desc })
  end

  --- An action on the entry under the cursor, then a refresh.
  local function act(f)
    return function()
      local s = state[buf] and state[buf].entries[fn.line(".")]
      if s then
        f(s)
        if api.nvim_buf_is_valid(buf) then
          M.render(buf)
        end
      end
    end
  end

  local function save()
    return act(function(s)
      local session_server = s.server and not s.plain
      if session_server and s.saved and fn.confirm("Overwrite the saved session " .. s.name .. "?", "&Yes\n&No", 2) ~= 1 then
        return
      end
      if s.current and s.plain then
        -- Fill in the command for the name: it teaches the command
        api.nvim_feedkeys(":Session save ", "ni", false)
      elseif s.current then
        sessman.save()
        if not api.nvim_buf_is_valid(buf) then
          M.open("") -- save() closed it
        end
      elseif not session_server then
        local why = s.plain and "unnamed: go there (<CR>) and :Session save {name}"
          or (s.name .. " isn't open: open it (<CR>) to save it")
        api.nvim_echo({ { "sessman: " .. why } }, false, {})
      else
        sessman.save_remote(s)
        vim.defer_fn(function()
          if api.nvim_buf_is_valid(buf) then
            M.render(buf)
          end
        end, 300)
      end
    end)
  end

  map("<CR>", act(sessman.open), "Open session")
  map("s", save(), "Save session")
  local function stop(s)
    sessman.stop(s, false, true) -- reopen the list where we land
  end
  map("X", act(stop), "Stop (close) session")
  map("D", act(sessman.delete), "Delete session")

  --- Visual mode: an action on all the selected entries, then a refresh.
  local function selected(f)
    return function()
      local from, to = fn.line("v"), fn.line(".")
      vim.cmd("normal! \27") -- leave visual mode
      local entries = {}
      for l = math.min(from, to), math.max(from, to) do
        entries[#entries + 1] = state[buf].entries[l]
      end
      if #entries > 0 then
        f(entries)
        if api.nvim_buf_is_valid(buf) then
          M.render(buf)
        end
      end
    end
  end
  vim.keymap.set("x", "X", selected(stop), { buffer = buf, desc = "Stop the selected sessions" })
  vim.keymap.set("x", "D", selected(sessman.delete), { buffer = buf, desc = "Delete the selected sessions" })
  vim.keymap.set("n", "co<Space>", ":Session open ", { buffer = buf, desc = "Populate :Session open" })
  vim.keymap.set("n", "cn<Space>", ":Session new ", { buffer = buf, desc = "Populate :Session new" })
  vim.keymap.set("n", "cs<Space>", ":Session save ", { buffer = buf, desc = "Populate :Session save" })
  map(")", function()
    jump(vim.fn.sort(vim.tbl_keys(state[buf].entries), "n"), 1)
  end, "Next session")
  map("(", function()
    jump(vim.fn.sort(vim.tbl_keys(state[buf].entries), "n"), -1)
  end, "Previous session")
  map("]]", function()
    jump(state[buf].groups, 1)
  end, "Next group")
  map("[[", function()
    jump(state[buf].groups, -1)
  end, "Previous group")
  map("gq", "<Cmd>bwipeout<CR>", "Close")
  map("g?", "<Cmd>help sessman-maps<CR>", "Help")

  api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    callback = function()
      state[buf] = nil
    end,
  })
end

--- Without a position modifier, split at the screen's edge, like :Git.
---@param mods string
---@return string
local function edge(mods)
  for word in mods:gmatch("%a+") do
    if vim.tbl_contains({ "aboveleft", "belowright", "leftabove", "rightbelow", "topleft", "botright", "tab" }, word) then
      return mods
    end
  end
  local after = vim.o.splitbelow
  if mods:find("vert") then
    after = vim.o.splitright
  end
  return (after and "botright " or "topleft ") .. mods
end

--- Focus the list if visible, else open it (honouring <mods>).
---@param mods string
function M.open(mods)
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_get_name(buf) == M.name then
      local win = fn.bufwinid(buf)
      if vim.bo[buf].filetype ~= "sessman" then
        -- An empty stand-in restored by an old session file
        api.nvim_buf_delete(buf, { force = true })
      elseif win ~= -1 then
        api.nvim_set_current_win(win)
        return M.render(buf)
      end
    end
  end

  vim.cmd(edge(mods) .. " split " .. M.name)
end

return M
