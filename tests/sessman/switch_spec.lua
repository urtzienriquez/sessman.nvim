local env = require("tests.helpers.env")

describe("switching sessions", function()
  local sessman

  before_each(function()
    env.setup()
    vim.cmd("runtime plugin/sessman.lua")
    sessman = env.fresh("sessman")
    for _, f in ipairs({ "a.txt", "b.txt", "c.txt" }) do
      vim.fn.writefile({ f }, env.project .. "/" .. f)
    end
  end)

  after_each(function()
    vim.g.sessman_autosave = nil
    vim.g.sessman_shada = nil
    vim.g.sessman_exclude = nil
    env.teardown()
  end)

  --- Session "one" with a.txt | b.txt, "two" with c.txt; in "two".
  local function two_sessions()
    vim.cmd.edit(env.project .. "/a.txt")
    vim.cmd.vsplit(env.project .. "/b.txt")
    sessman.save("one")
    sessman.new("two")
    vim.cmd.edit(env.project .. "/c.txt")
    sessman.save()
  end

  it("loads the other session's layout, wiping this one's buffers", function()
    two_sessions()
    assert.same({ "c.txt" }, env.listed())
    sessman.switch("one")
    assert.equals("one", sessman.current().name)
    assert.same({ "a.txt", "b.txt" }, env.listed())
    assert.equals(2, #vim.api.nvim_list_wins())
    assert.equals("one", sessman.last())
  end)

  it("new starts empty, in the project, and is saved at once", function()
    vim.cmd.edit(env.project .. "/a.txt")
    sessman.save("one")
    vim.fn.chdir(env.root)
    sessman.new("two")
    assert.same({}, env.listed())
    assert.equals(1, #vim.api.nvim_list_wins())
    assert.equals(env.project, vim.fn.getcwd())
    assert.equals(1, vim.fn.filereadable(sessman.current().file))
  end)

  it("new refuses an existing session", function()
    env.write_session("one")
    sessman.new("one")
    assert.matches("one exists; to go there: :Session one", env.echoed[#env.echoed])
  end)

  it("refuses to leave unsaved changes; ! discards them", function()
    two_sessions()
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "changed" })
    sessman.switch("one")
    assert.matches("c%.txt has unsaved changes %(add ! to discard them%)", env.echoed[#env.echoed])
    assert.equals("two", sessman.current().name)
    sessman.switch("one", { bang = true })
    assert.equals("one", sessman.current().name)
    assert.same({ "c" .. ".txt" }, vim.fn.readfile(env.project .. "/c.txt"))
  end)

  it("asks before creating a session; no starts nothing", function()
    local asked = env.stub_confirm(2)
    sessman.switch("fresh")
    assert.matches("^Create session fresh in ", asked[1])
    assert.is_nil(sessman.current())
    env.stub_confirm(1)
    sessman.switch("fresh")
    assert.equals("fresh", sessman.current().name)
  end)

  it("says so when it's the current session", function()
    sessman.save("one")
    sessman.switch("one")
    assert.equals("Already in session one", env.echoed[#env.echoed])
  end)

  it(":Session - goes back and forth", function()
    two_sessions()
    vim.cmd("Session one")
    vim.cmd("Session -")
    assert.equals("two", sessman.current().name)
    vim.cmd("Session -")
    assert.equals("one", sessman.current().name)
  end)

  it("saves the session it leaves if it autosaves", function()
    vim.g.sessman_autosave = true
    two_sessions()
    vim.cmd.split(env.project .. "/a.txt")
    sessman.switch("one")
    local file = table.concat(vim.fn.readfile(sessman.session(env.project, "two").file), "\n")
    assert.matches("a%.txt", file)
  end)

  it("without autosave, leaves the file of the session it leaves alone", function()
    two_sessions()
    vim.cmd.split(env.project .. "/a.txt")
    sessman.switch("one")
    local file = table.concat(vim.fn.readfile(sessman.session(env.project, "two").file), "\n")
    assert.is_nil(file:find("a.txt", 1, true))
  end)

  it("keeps the project after :cd", function()
    two_sessions()
    vim.fn.chdir(env.root)
    sessman.switch("one")
    assert.equals("one", sessman.current().name)
    assert.equals(env.project, sessman.project())
  end)

  it("keeps excluded buffers (e.g. a REPL) across switches", function()
    vim.g.sessman_exclude = { "R-console" }
    two_sessions()
    vim.cmd("split | enew | file R-console")
    local repl = vim.api.nvim_get_current_buf()
    sessman.switch("one")
    assert.is_true(vim.api.nvim_buf_is_valid(repl))
  end)

  it("stops the terminals of the session it leaves", function()
    two_sessions()
    vim.cmd("split | terminal sleep 100")
    local job = vim.bo.channel
    sessman.switch("one", { bang = true })
    assert.equals(-3, vim.fn.jobwait({ job }, 0)[1]) -- gone
  end)

  it("each session's own ShaDa follows it", function()
    vim.g.sessman_shada = true
    two_sessions()
    local two = sessman.current()
    assert.equals(two.shada, vim.o.shadafile)
    sessman.switch("one")
    assert.equals(sessman.session(env.project, "one").shada, vim.o.shadafile)
  end)

  it("reports a session that fails to load, and doesn't autosave over it", function()
    vim.g.sessman_autosave = true
    env.write_session("broken", { "nosuchcommand" })
    sessman.save("one")
    sessman.switch("broken")
    assert.matches("E492", vim.g.sessman_load_error)
    sessman.autosave()
    assert.same({ "nosuchcommand" }, vim.fn.readfile(sessman.session(env.project, "broken").file))
  end)

  it("picks among the other sessions, last saved first", function()
    two_sessions()
    local shown
    local select = vim.ui.select
    vim.ui.select = function(items, opts, cb)
      shown = vim.tbl_map(opts.format_item, items)
      cb(items[1])
    end
    vim.cmd("Session open")
    vim.ui.select = select
    assert.equals(1, #shown)
    assert.matches("^one +just now$", shown[1])
    vim.wait(100, function()
      return sessman.current().name == "one"
    end)
    assert.equals("one", sessman.current().name)
  end)

  describe("autoload", function()
    it("loads the session used last in the project", function()
      two_sessions()
      vim.cmd("silent! %bwipeout!")
      vim.g.sessman_session = nil
      sessman.autoload()
      assert.equals("two", sessman.current().name)
      assert.same({ "c.txt" }, env.listed())
    end)

    it("does nothing when there is a buffer to edit", function()
      two_sessions()
      vim.g.sessman_session = nil
      vim.cmd("enew")
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "from stdin" })
      sessman.autoload()
      assert.is_nil(sessman.current())
    end)
  end)
end)
