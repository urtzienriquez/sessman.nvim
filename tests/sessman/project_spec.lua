local env = require("tests.helpers.env")

describe(":Session project", function()
  local sessman, other

  before_each(function()
    env.setup()
    vim.cmd("runtime plugin/sessman.lua")
    sessman = env.fresh("sessman")
    -- Another project (a git root) with a subdirectory and a file
    other = env.root .. "/other"
    vim.fn.mkdir(other .. "/.git", "p")
    vim.fn.mkdir(other .. "/src", "p")
    vim.fn.writefile({ "x" }, other .. "/x.txt")
    vim.fn.writefile({ "a" }, env.project .. "/a.txt")
  end)

  after_each(function()
    vim.g.sessman_autosave = nil
    env.teardown()
  end)

  --- A saved session "main" of the other project, showing x.txt.
  local function other_session()
    local s = sessman.session(other, "main")
    vim.fn.mkdir(vim.fs.dirname(s.file), "p")
    vim.fn.writefile({ "cd " .. vim.fn.fnameescape(other), "edit x.txt" }, s.file)
    vim.fn.writefile({ "main" }, vim.fs.dirname(s.file) .. "/.last")
    return s
  end

  it("moves to another project and loads the session used last there", function()
    other_session()
    vim.cmd.edit(env.project .. "/a.txt")
    sessman.save("here")
    vim.cmd("Session project " .. vim.fn.fnameescape(other))
    assert.equals(other, sessman.project())
    assert.equals("main", sessman.current().name)
    assert.equals(other, vim.fn.getcwd())
    assert.same({ "x.txt" }, env.listed())
  end)

  it("a subdirectory means its project", function()
    sessman.switch_project(other .. "/src")
    assert.equals(other, sessman.project())
  end)

  it("a project without sessions is unnamed and empty, in its root", function()
    vim.cmd.edit(env.project .. "/a.txt")
    sessman.switch_project(other)
    assert.is_nil(sessman.current())
    assert.equals(other, sessman.project())
    assert.equals(other, vim.fn.getcwd())
    assert.same({}, env.listed())
    assert.matches("no session yet", env.echoed[#env.echoed])
    -- It stays there through :cd, and new sessions go there
    vim.fn.chdir(env.root)
    sessman.save("fresh")
    assert.equals(other, sessman.current().project)
  end)

  it("- goes back to the previous project and its session", function()
    other_session()
    vim.cmd.edit(env.project .. "/a.txt")
    sessman.save("here")
    sessman.switch_project(other)
    vim.cmd("Session project -")
    assert.equals(env.project, sessman.project())
    assert.equals("here", sessman.current().name)
    assert.same({ "a.txt" }, env.listed())
  end)

  it(":Session - doesn't jump back to the other project's session", function()
    sessman.save("here")
    sessman.switch_project(other)
    vim.cmd("Session -")
    assert.equals("no previous session", env.echoed[#env.echoed]:gsub("^sessman: ", ""))
    assert.equals(other, sessman.project())
  end)

  it("refuses to leave unsaved changes; ! discards them", function()
    vim.cmd.edit(env.project .. "/a.txt")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "changed" })
    sessman.switch_project(other)
    assert.matches("unsaved changes", env.echoed[#env.echoed])
    assert.equals(env.project, sessman.project())
    vim.cmd("Session! project " .. vim.fn.fnameescape(other))
    assert.equals(other, sessman.project())
  end)

  it("saves the session it leaves if it autosaves", function()
    vim.g.sessman_autosave = true
    sessman.save("here")
    vim.cmd.edit(env.project .. "/a.txt")
    sessman.switch_project(other)
    local file = table.concat(vim.fn.readfile(sessman.session(env.project, "here").file), "\n")
    assert.matches("a%.txt", file)
  end)

  it("says so for this project, and for a missing directory", function()
    sessman.switch_project(env.project .. "/sub")
    assert.matches("Already in project", env.echoed[#env.echoed])
    sessman.switch_project(env.root .. "/nope")
    assert.matches("not a directory", env.echoed[#env.echoed])
    vim.cmd("Session project -")
    assert.matches("no previous project", env.echoed[#env.echoed])
  end)

  describe("projects()", function()
    it("offers projects with sessions, most recent first, not this one", function()
      env.write_session("mine")
      other_session()
      local gone = sessman.session(env.root .. "/gone", "x")
      vim.fn.mkdir(vim.fs.dirname(gone.file), "p")
      assert.same({ other }, sessman.projects())
    end)

    it("adds g:sessman_projects: paths and globs, or a function", function()
      vim.fn.mkdir(env.root .. "/code/one/.git", "p")
      vim.fn.mkdir(env.root .. "/code/two/.git", "p")
      vim.g.sessman_projects = { env.root .. "/code/*", other .. "/src" }
      assert.same({ env.root .. "/code/one", env.root .. "/code/two", other }, sessman.projects())
      vim.g.sessman_projects = function()
        return { other }
      end
      assert.same({ other }, sessman.projects())
    end)

    it("adds zoxide's directories unless g:sessman_zoxide is false", function()
      local bin = env.root .. "/bin"
      vim.fn.mkdir(bin, "p")
      vim.fn.writefile({ "#!/bin/sh", "echo " .. other .. "/src", "echo " .. env.root .. "/nope" }, bin .. "/zoxide")
      vim.fn.setfperm(bin .. "/zoxide", "rwxr-xr-x")
      local path = vim.env.PATH
      vim.env.PATH = bin .. ":" .. path
      assert.same({}, sessman.projects())
      vim.g.sessman_zoxide = nil
      assert.same({ other }, sessman.projects())
      vim.env.PATH = path
    end)
  end)

  it("picks a project, showing the session it would load", function()
    other_session()
    local shown
    local select = vim.ui.select
    vim.ui.select = function(items, opts, cb)
      shown = vim.tbl_map(opts.format_item, items)
      cb(items[1])
    end
    vim.cmd("Session project")
    vim.ui.select = select
    assert.matches("^" .. vim.pesc(vim.fn.fnamemodify(other, ":~")) .. " +main$", shown[1])
    vim.wait(100, function()
      return sessman.project() == other
    end)
    assert.equals(other, sessman.project())
  end)

  it("completes -, known projects, then any directory", function()
    other_session()
    local items = sessman.complete("", "Session project ")
    assert.same({ "-", vim.fn.fnamemodify(other, ":~") }, items)
    local dirs = sessman.complete(env.root .. "/oth", "Session project " .. env.root .. "/oth")
    assert.is_true(vim.tbl_contains(dirs, env.root .. "/other/"))
  end)
end)
