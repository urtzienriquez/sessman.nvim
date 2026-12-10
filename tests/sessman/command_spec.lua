local env = require("tests.helpers.env")

describe(":Session / :S", function()
  local sessman

  before_each(function()
    env.setup()
    vim.cmd("runtime plugin/sessman.lua")
    sessman = env.fresh("sessman")
    env.fresh("sessman.buffer")
  end)

  after_each(function()
    vim.g.sessman_shada = nil
    env.teardown()
  end)

  local function last_error()
    return env.echoed[#env.echoed]
  end

  it("without arguments opens the list, also as :S", function()
    vim.cmd("S")
    assert.equals("sessman://sessions", vim.api.nvim_buf_get_name(0))
  end)

  it(":Session {name} switches to it; open {name} too", function()
    env.write_session("coding", { "let g:loaded_coding = 1" })
    env.write_session("review")
    vim.cmd("Session coding")
    assert.equals("coding", sessman.current().name)
    assert.equals(1, vim.g.loaded_coding)
    vim.cmd("Session open review")
    assert.equals("review", sessman.current().name)
    vim.g.loaded_coding = nil
  end)

  it(":Session {name} with more words is an error, not a guess", function()
    vim.cmd("Session coding extra")
    assert.matches("unknown subcommand 'coding'", last_error())
  end)

  it(":Session! discards unsaved changes", function()
    env.write_session("coding")
    vim.cmd("enew")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "x" })
    vim.cmd("Session coding")
    assert.matches("unsaved changes", last_error())
    vim.cmd("Session! coding")
    assert.equals("coding", sessman.current().name)
  end)

  it("new creates without asking", function()
    local asked = env.stub_confirm(2)
    vim.cmd("Session new fresh")
    assert.equals(0, #asked)
    assert.equals("fresh", sessman.current().name)
  end)

  it("save without a name in an unnamed nvim starts :Session save for the name", function()
    vim.cmd("Session save")
    env.feed("mine<CR>") -- as typed after the prefilled command
    assert.equals("mine", sessman.current().name)
    assert.equals(1, vim.fn.filereadable(sessman.current().file))
  end)

  it("save names an unnamed nvim; save! overwrites", function()
    env.write_session("taken")
    vim.cmd("Session save taken")
    assert.matches("add ! to override", last_error())
    vim.cmd("Session! save taken")
    assert.equals("taken", sessman.current().name)
  end)

  it("delete needs an existing session", function()
    vim.cmd("Session delete")
    assert.matches("argument required: :Session delete {name}", last_error())
    vim.cmd("Session delete nope")
    assert.matches("no session nope", last_error())
    env.write_session("old")
    env.stub_confirm(1)
    vim.cmd("Session delete old")
    assert.equals(0, #sessman.list())
  end)

  it("deleting this session leaves the layout, unnamed", function()
    vim.cmd.edit(env.project .. "/a.txt")
    sessman.save("mine")
    env.stub_confirm(1)
    vim.cmd("Session delete mine")
    assert.is_nil(sessman.current())
    assert.same({ "a.txt" }, env.listed())
    assert.is_nil(sessman.last())
  end)

  it("other projects' sessions point to another nvim", function()
    vim.cmd("Session ~/elsewhere:coding")
    assert.matches("use another nvim %(:connect%)", last_error())
  end)

  it("g:sessman_shada gives every session its own ShaDa", function()
    vim.g.sessman_shada = true
    vim.cmd("Session save mine")
    local s = sessman.current()
    assert.equals(1, vim.fn.filereadable(s.shada))
    assert.equals(s.shada, vim.o.shadafile)
  end)

  it("rejects extra arguments", function()
    vim.cmd("Session save a b")
    assert.matches("too many arguments", last_error())
  end)

  describe("completion", function()
    before_each(function()
      env.write_session("coding")
      env.write_session("review")
    end)

    it("completes subcommands, -, then the sessions", function()
      assert.same({ "open", "new", "save", "delete", "project", "-", "coding", "review" }, sessman.complete("", "Session "))
    end)

    it("leaves out this session, except to save or delete it", function()
      vim.g.sessman_session = { project = env.project, name = "coding" }
      assert.same({ "review" }, sessman.complete("", "Session open "))
      assert.same({ "coding", "review" }, sessman.complete("", "Session save "))
      assert.same({ "coding", "review" }, sessman.complete("", "Session delete "))
    end)

    it("completes nothing for new, fuzzily otherwise", function()
      assert.same({}, sessman.complete("", "Session new "))
      assert.same({ "review" }, sessman.complete("rvw", "Session open rvw"))
    end)
  end)
end)
