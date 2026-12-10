--- The :Session buffer, like fugitive's summary buffer: the sessions of this
--- nvim's project.

local M = {}

local api, fn = vim.api, vim.fn

M.name = "sessman://sessions"

---@type table<integer, { entries: table<integer, sessman.Entry> }>
local state = {}

--- What's next to an entry: where it stands, in words.
---@param s sessman.Entry
local function details(s)
  local out = { s.current and "here" or nil }
  if not s.saved then
    out[#out + 1] = "not saved"
  elseif not (s.current and vim.g.sessman_autosave) then
    -- (this session, autosaving, is always saved: no time to show)
    out[#out + 1] = require("sessman").ago(s.mtime or os.time())
  end
  return table.concat(out, ", ")
end

local function pad(text, width)
  return text .. (" "):rep(width - fn.strdisplaywidth(text))
end

---@param buf integer
function M.render(buf)
  local sessman = require("sessman")
  local list = sessman.list()
  table.sort(list, function(a, b)
    return a.name < b.name
  end)

  local cur = sessman.current()
  local session = cur and cur.name or "(unnamed)"
  if cur and vim.g.sessman_autosave and vim.uv.fs_stat(cur.file) then
    session = session .. "  (autosave)"
  end
  local lines = {
    "Session: " .. session,
    "Project: " .. fn.fnamemodify(sessman.project(), ":~"),
    "Help:    g?",
  }
  local st = { entries = {} }
  if #list > 0 then
    local width = 0
    for _, s in ipairs(list) do
      width = math.max(width, fn.strdisplaywidth(s.name))
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = ("Sessions (%d)"):format(#list)
    for _, s in ipairs(list) do
      lines[#lines + 1] = (("  " .. pad(s.name, width) .. "  " .. details(s)):gsub("%s+$", ""))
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
      state[buf] = nil
      vim.schedule(function()
        pcall(api.nvim_del_augroup_by_id, group)
      end)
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

  map("<CR>", act(function(s)
    sessman.switch(s.name)
  end), "Switch to session")
  local save = act(function(s)
    if not s.current then
      return api.nvim_echo({ { "sessman: " .. s.name .. " isn't this session: switch to it (<CR>) to save it" } }, false, {})
    end
    sessman.save()
    if not api.nvim_buf_is_valid(buf) then
      M.open("") -- save() closed it
    end
  end)
  map("s", function()
    if not sessman.current() then
      -- Unnamed: fill in the command for the name; it teaches the command
      return api.nvim_feedkeys(":Session save ", "ni", false)
    end
    save()
  end, "Save session")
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
  vim.keymap.set("x", "D", selected(sessman.delete), { buffer = buf, desc = "Delete the selected sessions" })
  vim.keymap.set("n", "co<Space>", ":Session open ", { buffer = buf, desc = "Populate :Session open" })
  vim.keymap.set("n", "cn<Space>", ":Session new ", { buffer = buf, desc = "Populate :Session new" })
  vim.keymap.set("n", "cs<Space>", ":Session save ", { buffer = buf, desc = "Populate :Session save" })
  vim.keymap.set("n", "cp<Space>", ":Session project ", { buffer = buf, desc = "Populate :Session project" })
  map(")", function()
    jump(vim.fn.sort(vim.tbl_keys(state[buf].entries), "n"), 1)
  end, "Next session")
  map("(", function()
    jump(vim.fn.sort(vim.tbl_keys(state[buf].entries), "n"), -1)
  end, "Previous session")
  map("gq", "<Cmd>bwipeout<CR>", "Close")
  map("g?", "<Cmd>help sessman-maps<CR>", "Help")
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
