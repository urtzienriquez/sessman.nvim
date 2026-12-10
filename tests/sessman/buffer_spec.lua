local env = require("tests.helpers.env")

describe("sessman://sessions", function()
  local sessman, P

  before_each(function()
    env.setup()
    vim.cmd("runtime plugin/sessman.lua")
    sessman = env.fresh("sessman")
    env.fresh("sessman.buffer")
    env.write_session("coding")
    env.write_session("review")
    P = vim.fn.fnamemodify(env.project, ":~")
  end)

  after_each(function()
    vim.g.sessman_autosave = nil
    env.teardown()
  end)

  local function lines()
    return vim.api.nvim_buf_get_lines(0, 0, -1, false)
  end

  --- The entries as "name  details" (columns squeezed).
  local function entries()
    local out
    for _, line in ipairs(lines()) do
      if out then
        out[#out + 1] = (line:gsub("^  ", ""):gsub("%s%s+", "  "))
      elseif line:match("^Sessions %(%d+%)$") then
        out = {}
      end
    end
    return out
  end

  local function goto_entry(name)
    for i, line in ipairs(lines()) do
      if (line .. "  "):find("^  " .. vim.pesc(name) .. "  ") then
        return vim.api.nvim_win_set_cursor(0, { i, 0 })
      end
    end
    error("no " .. name)
  end

  it("opens at the top spanning the full width, like fugitive's :Git", function()
    vim.cmd("vsplit")
    vim.cmd("Session")
    assert.equals(3, #vim.api.nvim_list_wins())
    assert.equals(1, vim.fn.winnr())
    assert.equals(vim.o.columns, vim.fn.winwidth(0))
    vim.cmd("close")
    vim.o.splitbelow = true
    vim.cmd("Session")
    assert.equals(vim.fn.winnr("$"), vim.fn.winnr(), "botright with 'splitbelow'")
    vim.o.splitbelow = false
  end)

  it("shows headers and this project's sessions", function()
    vim.cmd("Session")
    assert.equals("sessman", vim.bo.filetype)
    assert.equals("nofile", vim.bo.buftype)
    assert.is_false(vim.bo.modifiable)
    local l = lines()
    assert.equals("Session: (unnamed)", l[1])
    assert.equals("Project: " .. P, l[2])
    assert.equals("Help:    g?", l[3])
    assert.equals("", l[4])
    assert.equals("Sessions (2)", l[5])
    assert.same({ "coding  just now", "review  just now" }, entries())
  end)

  it("marks this session, and one not saved yet", function()
    sessman.switch("coding")
    vim.g.sessman_session = { project = env.project, name = "fresh" }
    vim.cmd("Session")
    assert.same({ "coding  just now", "fresh  here, not saved", "review  just now" }, entries())
  end)

  it("with autosave, this session shows no save time", function()
    vim.g.sessman_autosave = true
    sessman.switch("coding")
    vim.cmd("Session")
    assert.equals("Session: coding  (autosave)", lines()[1])
    assert.same({ "coding  here", "review  just now" }, entries())
  end)

  it("keeps showing this project after :cd", function()
    vim.cmd.cd(env.root)
    vim.cmd("Session")
    assert.equals("Project: " .. P, lines()[2])
    assert.equals(2, #entries())
  end)

  it("re-reading it (:edit) adds no second set of autocmds, and shows new sessions", function()
    vim.cmd("Session")
    local buf = vim.api.nvim_get_current_buf()
    local function count()
      return #vim.api.nvim_get_autocmds({ group = "sessman_buffer_" .. buf })
    end
    local n = count()
    env.write_session("later")
    vim.cmd("edit")
    vim.cmd("edit")
    assert.equals(n, count())
    goto_entry("later")
  end)

  it("<CR> switches to the session under the cursor", function()
    vim.cmd("Session")
    goto_entry("review")
    env.feed("<CR>")
    assert.equals("review", sessman.current().name)
  end)

  it("D deletes; visual D deletes the selected ones", function()
    env.write_session("third")
    env.stub_confirm(1)
    vim.cmd("Session")
    goto_entry("third")
    env.feed("D")
    assert.same({ "coding  just now", "review  just now" }, entries())
    goto_entry("coding")
    env.feed("Vj")
    env.feed("D")
    assert.is_nil(entries())
    assert.equals(0, #sessman.list())
  end)

  it("s saves this session", function()
    sessman.switch("coding")
    vim.cmd.edit(env.project .. "/a.txt")
    vim.cmd("Session")
    goto_entry("coding")
    env.feed("s")
    assert.matches("a%.txt", table.concat(vim.fn.readfile(sessman.current().file), "\n"))
    assert.equals("sessman", vim.bo.filetype, "the list is open again")
  end)

  it("s on another session explains; in an unnamed nvim it starts :Session save", function()
    vim.cmd("Session")
    goto_entry("coding")
    vim.g.sessman_session = { project = env.project, name = "review" }
    env.feed("s")
    assert.matches("coding isn't this session", env.echoed[#env.echoed])
    vim.g.sessman_session = nil
    env.feed("smine<CR>") -- as typed, or in a macro
    assert.equals("mine", vim.g.sessman_session.name)
  end)

  it("navigates with ) ( and closes with gq", function()
    vim.cmd.edit(env.project .. "/a.txt")
    vim.cmd("Session")
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    env.feed(")")
    assert.matches("coding", vim.api.nvim_get_current_line())
    env.feed(")")
    assert.matches("review", vim.api.nvim_get_current_line())
    env.feed("(")
    assert.matches("coding", vim.api.nvim_get_current_line())
    env.feed("gq")
    assert.equals(1, #vim.api.nvim_list_wins())
    assert.is_nil(env.find_buf("sessman://sessions"))
  end)

  it("gq works as the only window, also with a floating window open", function()
    vim.cmd.edit(env.project .. "/a.txt")
    vim.cmd("Session")
    vim.cmd("only")
    vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, {
      relative = "editor",
      row = 1,
      col = 1,
      width = 5,
      height = 1,
    }) -- like ui2's command line
    env.feed("gq")
    assert.is_nil(env.find_buf("sessman://sessions"))
    assert.equals("a.txt", vim.fs.basename(vim.api.nvim_buf_get_name(0)))
  end)

  it("replaces an empty stand-in restored by an old session file", function()
    vim.cmd("enew | file sessman://sessions")
    vim.cmd.edit(env.project .. "/a.txt")
    vim.cmd("Session")
    assert.equals("sessman", vim.bo.filetype)
    goto_entry("coding")
  end)

  it("co/cn/cs<Space> start :Session open/new/save", function()
    vim.cmd("Session")
    assert.equals(":Session open ", vim.fn.maparg("co<Space>", "n"))
    assert.equals(":Session new ", vim.fn.maparg("cn<Space>", "n"))
    assert.equals(":Session save ", vim.fn.maparg("cs<Space>", "n"))
    assert.equals("", vim.fn.maparg("X", "n"))
  end)
end)
