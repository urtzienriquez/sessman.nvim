local env = require("tests.helpers.env")

describe("model", function()
  local sessman

  before_each(function()
    env.setup()
    sessman = env.fresh("sessman")
  end)

  after_each(env.teardown)

  it("keeps the %-encoded session layout", function()
    local s = sessman.session("/a/b", "coding")
    assert.equals(env.root .. "/sessions/%a%b/coding.vim", s.file)
    assert.equals(env.root .. "/sessions/%a%b/coding.shada", s.shada)
  end)

  describe("project()", function()
    it("is the root of where nvim started", function()
      vim.g.sessman_cwd = env.project .. "/sub"
      assert.equals(env.project, sessman.project())
    end)

    it("uses g:sessman_root_markers, like LSP's root_markers", function()
      vim.fn.writefile({}, env.project .. "/sub/DESCRIPTION")
      vim.g.sessman_cwd = env.project .. "/sub"
      vim.g.sessman_root_markers = { "DESCRIPTION" }
      assert.equals(env.project .. "/sub", sessman.project())
      vim.g.sessman_root_markers = nil
    end)

    it("doesn't follow :cd", function()
      vim.fn.chdir(env.root)
      assert.equals(env.project, sessman.project())
    end)

    it("is the current session's", function()
      vim.g.sessman_session = { project = "/elsewhere", name = "x" }
      assert.equals("/elsewhere", sessman.project())
    end)
  end)

  describe("list()", function()
    it("finds this project's sessions only", function()
      env.write_session("coding")
      env.write_session("review")
      local other = sessman.session(env.root .. "/other", "theirs")
      vim.fn.mkdir(vim.fs.dirname(other.file), "p")
      vim.fn.writefile({}, other.file)
      local names = vim.tbl_map(function(s)
        return s.name
      end, sessman.list())
      table.sort(names)
      assert.same({ "coding", "review" }, names)
    end)

    it("ignores other files", function()
      env.write_session("coding")
      local d = vim.fs.dirname(sessman.session(env.project, "x").file)
      vim.fn.writefile({}, d .. "/notes.txt")
      vim.fn.writefile({ "coding" }, d .. "/.last")
      assert.equals(1, #sessman.list())
    end)

    it("includes this session before it is saved", function()
      vim.g.sessman_session = { project = env.project, name = "fresh" }
      local l = sessman.list()
      assert.equals(1, #l)
      assert.is_true(l[1].current)
      assert.is_nil(l[1].saved)
    end)
  end)

  describe("resolve()", function()
    it("finds a session by name, or makes a new one", function()
      env.write_session("coding")
      assert.is_true(sessman.resolve("coding").saved)
      local new = sessman.resolve("fresh")
      assert.equals(env.project, new.project)
      assert.is_nil(new.saved)
    end)

    it("refuses other projects and bad names", function()
      local s, msg = sessman.resolve("other:coding")
      assert.is_nil(s)
      assert.matches("another nvim", msg)
      assert.matches("use another nvim", select(2, sessman.resolve("~/x/coding")))
    end)
  end)

  it("previous() is the session this nvim was in, else the one used last", function()
    env.write_session("a")
    env.write_session("b")
    assert.is_nil(sessman.previous())
    vim.fn.writefile({ "b" }, vim.fs.dirname(sessman.session(env.project, "x").file) .. "/.last")
    assert.equals("b", sessman.previous())
    vim.g.sessman_previous = "a"
    assert.equals("a", sessman.previous())
    vim.g.sessman_session = { project = env.project, name = "a" }
    assert.equals("b", sessman.previous()) -- not this one
  end)
end)
