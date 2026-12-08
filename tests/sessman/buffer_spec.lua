local env = require("tests.helpers.env")

describe("sessman://sessions", function()
  local sessman, connects
  -- :connect ssh:// is Nvim 0.13+
  local it_ssh = vim.fn.has("nvim-0.13") == 1 and it or pending

  before_each(function()
    env.setup()
    vim.cmd("runtime plugin/sessman.lua")
    sessman = env.fresh("sessman")
    env.fresh("sessman.buffer")
    connects = env.stub_connect()
    env.write_session(env.project, "coding")
    env.write_session(false, "notes")
  end)

  after_each(env.teardown)

  local function lines()
    return vim.api.nvim_buf_get_lines(0, 0, -1, false)
  end

  --- Lines of a section, without its title, or nil if it isn't shown.
  local function section(title)
    local l, out = lines(), nil
    for _, line in ipairs(l) do
      if out then
        if line == "" then
          break
        end
        out[#out + 1] = line
      elseif line:match("^" .. vim.pesc(title) .. " %(%d+%)$") then
        out = {}
      end
    end
    return out
  end

  --- Put the cursor on the entry of `name` ("project:name") in section `title`.
  local function goto_entry(title, name)
    local inside = false
    for i, line in ipairs(lines()) do
      if line:match("^" .. vim.pesc(title) .. " %(") then
        inside = true
      elseif inside and line == "" then
        break
      elseif inside and line:find(":" .. vim.pesc(name) .. "%f[%s%z]") then
        return vim.api.nvim_win_set_cursor(0, { i, 0 })
      end
    end
    error(("no %s in %s"):format(name, title))
  end

  --- Expected section lines: { project, name, details? } rows, aligned.
  local function rows(list)
    local labels, width = {}, 0
    for i, r in ipairs(list) do
      labels[i] = (r[1] and vim.fn.fnamemodify(r[1], ":~") or "global") .. ":" .. r[2]
      width = math.max(width, vim.fn.strdisplaywidth(labels[i]))
    end
    return vim.tbl_map(function(i)
      local line = "  " .. labels[i] .. (" "):rep(width - vim.fn.strdisplaywidth(labels[i])) .. "  " .. (list[i][3] or "")
      return (line:gsub("%s+$", ""))
    end, vim.fn.range(1, #list))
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
    assert.equals(vim.o.columns, vim.fn.winwidth(0))
    vim.o.splitbelow = false
  end)

  it("shows headers; this plain nvim is (no session) under Servers", function()
    vim.cmd("Session")
    assert.equals("sessman", vim.bo.filetype)
    assert.equals("nofile", vim.bo.buftype)
    assert.is_false(vim.bo.modifiable)
    local l = lines()
    assert.equals("Session: (no session)", l[1])
    assert.equals("Project: " .. vim.fn.fnamemodify(env.project, ":~"), l[2])
    assert.equals("Help:    g?", l[3])
    assert.equals("", l[4])
    assert.equals("Servers (1)", l[5])
    assert.same(rows({ { env.project, "(no session)", "current" } }), section("Servers"))
  end)

  it("lists project:name, current project first, global last", function()
    vim.fn.mkdir(env.root .. "/aaa", "p")
    env.write_session(env.root .. "/aaa", "x")
    env.write_session(env.project, "review")
    vim.cmd("Session")
    assert.same(
      rows({
        { env.project, "coding", "just now" },
        { env.project, "review", "just now" },
        { env.root .. "/aaa", "x", "just now" },
        { false, "notes", "just now" },
      }),
      section("Sessions")
    )
  end)

  it("lists running sessions and plain nvims together", function()
    sessman.load("coding")
    sessman.new("fresh")
    vim.cmd("Session")
    assert.same(
      rows({
        { env.project, "(no session)", "current" },
        { env.project, "coding", "just now" },
        { env.project, "fresh", "not saved" },
      }),
      section("Servers")
    )
    assert.same(rows({ { false, "notes", "just now" } }), section("Sessions"))
  end)

  it("lists other plain nvims under their directory", function()
    local job = vim.fn.jobstart({
      vim.v.progpath,
      "--clean",
      "--headless",
      "--cmd",
      [[call serverstart(printf('%s/nvim.%d.0', stdpath('run'), getpid()))]],
    }, { cwd = env.project .. "/sub" })
    vim.wait(2000, function()
      return #vim.fn.globpath(vim.fn.stdpath("run"), "nvim.*", false, true) > 0
    end)
    vim.cmd("Session")
    vim.fn.jobstop(job)
    assert.same(
      rows({ { env.project, "(no session)", "current" }, { env.project .. "/sub", "(no session)" } }),
      section("Servers")
    )
  end)

  it("once saved, the current nvim is listed by its name", function()
    sessman.save("mine")
    sessman.load("coding")
    local s = sessman.resolve("coding", sessman.list())
    env.remote(s.sock, "vim.fn.chdir('sub')")
    vim.cmd("Session")
    assert.equals("Session: mine", lines()[1])
    assert.equals("Servers (2)", lines()[5])
    assert.same(
      rows({ { env.project, "coding", "just now, in sub/" }, { env.project, "mine", "current, just now" } }),
      section("Servers")
    )
  end)

  it("opens in a split with <mods> when the buffer isn't empty", function()
    vim.cmd.edit(env.project .. "/a.txt")
    vim.cmd("vertical Session")
    assert.equals(2, #vim.api.nvim_list_wins())
    assert.equals("sessman://sessions", vim.api.nvim_buf_get_name(0))
    vim.cmd("wincmd p")
    vim.cmd("Session")
    assert.equals(2, #vim.api.nvim_list_wins(), "focuses the existing window")
  end)

  it_ssh("lists ~/.ssh/config hosts under Hosts; <CR> connects", function()
    env.hosts = { "myhost" }
    vim.cmd("Session")
    assert.same({ "  ssh://myhost" }, section("Hosts"))
    vim.fn.search("ssh://myhost")
    env.feed("<CR>")
    assert.equals("ssh://myhost", connects[1].addr)
    assert.is_false(connects[1].stop)
  end)

  it("lists a detached remote-ssh session under Servers", function()
    local job = vim.fn.jobstart({
      vim.v.progpath,
      "--clean",
      "--headless",
      "--listen",
      vim.fn.stdpath("run") .. "/nvim-ssh.myhost.abc123",
    })
    vim.wait(2000, function()
      return #vim.fn.globpath(vim.fn.stdpath("run"), "nvim-ssh.*", false, true) > 0
    end)
    vim.cmd("Session")
    vim.fn.jobstop(job)
    local servers = section("Servers")
    assert.matches("^  ssh://myhost +ssh$", servers[#servers])
  end)

  it("<CR> goes to the session under the cursor", function()
    vim.cmd("Session")
    goto_entry("Sessions", "coding")
    env.feed("<CR>")
    assert.equals(sessman.session(env.project, "coding").sock, connects[1].addr)
    goto_entry("Servers", "coding")
  end)

  it("X stops and D deletes", function()
    sessman.load("coding")
    vim.cmd("Session")
    env.stub_confirm(1)
    goto_entry("Servers", "coding")
    env.feed("X")
    goto_entry("Sessions", "coding")
    env.feed("D")
    assert.same(rows({ { false, "notes", "just now" } }), section("Sessions"))
  end)

  it("visual X stops and visual D deletes the selected ones", function()
    sessman.new("fresh")
    sessman.new("other")
    vim.cmd("Session")
    local asked = env.stub_confirm(1)
    goto_entry("Servers", "fresh")
    env.feed("VjX") -- fresh and other
    assert.equals("Stop 2 servers?", asked[1])
    assert.is_nil(sessman.resolve("fresh", sessman.list()).server)
    assert.is_nil(sessman.resolve("other", sessman.list()).server)

    goto_entry("Sessions", "coding")
    env.feed("VjD") -- coding and global:notes
    assert.equals("Delete 2 sessions?", asked[2])
    assert.equals(0, vim.fn.filereadable(sessman.session(env.project, "coding").file))
    assert.equals(0, vim.fn.filereadable(sessman.session(false, "notes").file))
  end)

  it("s saves a running session", function()
    sessman.new("fresh")
    vim.cmd("Session")
    goto_entry("Servers", "fresh")
    env.feed("s")
    local s = sessman.session(env.project, "fresh")
    assert.is_true(vim.wait(2000, function()
      return vim.fn.filereadable(s.file) == 1
    end, 10))
  end)

  it("s asks before overwriting a saved session", function()
    sessman.load("coding") -- running, and saved as '" fake session'
    local s = sessman.session(env.project, "coding")
    vim.cmd("Session")
    local asked = env.stub_confirm(2) -- No
    goto_entry("Servers", "coding")
    env.feed("s")
    assert.matches("Overwrite the saved session coding", asked[1])
    vim.wait(300)
    assert.same({ '" fake session' }, vim.fn.readfile(s.file))
    env.stub_confirm(1) -- Yes
    env.feed("s")
    assert.is_true(vim.wait(2000, function()
      return vim.fn.readfile(s.file)[1] ~= '" fake session'
    end, 10))
  end)

  it("navigates with ) ( ]] [[ and closes with gq", function()
    sessman.new("fresh")
    vim.cmd.edit(env.project .. "/a.txt")
    vim.cmd("Session")
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    env.feed(")")
    assert.matches("current", vim.api.nvim_get_current_line())
    env.feed(")")
    assert.matches("fresh", vim.api.nvim_get_current_line())
    env.feed(")")
    assert.matches("coding", vim.api.nvim_get_current_line())
    env.feed("(")
    assert.matches("fresh", vim.api.nvim_get_current_line())
    env.feed("]]")
    assert.equals("Sessions (2)", vim.api.nvim_get_current_line())
    env.feed("[[")
    assert.equals("Servers (2)", vim.api.nvim_get_current_line())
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
    goto_entry("Sessions", "coding")
  end)

  it("co/cl/cn/cs<Space> start :Session connect/load/new/save", function()
    vim.cmd("Session")
    assert.equals(":Session connect ", vim.fn.maparg("co<Space>", "n"))
    assert.equals(":Session load ", vim.fn.maparg("cl<Space>", "n"))
    assert.equals(":Session new ", vim.fn.maparg("cn<Space>", "n"))
    assert.equals(":Session save ", vim.fn.maparg("cs<Space>", "n"))
    assert.equals("", vim.fn.maparg("c<Space>", "n"))
  end)

  it("refreshes when the working directory changes", function()
    vim.cmd.edit(env.project .. "/a.txt")
    vim.cmd("Session")
    vim.cmd("wincmd p")
    vim.fn.mkdir(env.root .. "/elsewhere", "p")
    vim.cmd.cd(env.root .. "/elsewhere")
    local buf = env.find_buf("sessman://sessions")
    local first = vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1]
    assert.equals("Project: " .. vim.fn.fnamemodify(env.root .. "/elsewhere", ":~"), first)
  end)

  describe("s / S on this plain nvim", function()
    --- The key fills in the command; the user types the name and <CR>.
    local function press(key)
      vim.cmd("Session")
      goto_entry("Servers", "(no session)")
      env.feed(key .. "mine<CR>") -- as typed, or in a macro
      return sessman.session(env.project, "mine")
    end

    it("s starts :Session save", function()
      local s = press("s")
      assert.equals(1, vim.fn.filereadable(s.file))
      assert.equals(0, vim.fn.filereadable(s.shada))
      assert.equals("mine", vim.g.sessman_session.name)
    end)

    it("S starts :Session save ++shada", function()
      local s = press("S")
      assert.equals(1, vim.fn.filereadable(s.shada))
      assert.equals(s.shada, vim.o.shadafile)
    end)
  end)

  it("D on a plain nvim says it's not a session", function()
    vim.cmd("Session")
    goto_entry("Servers", "(no session)")
    env.feed("D")
    assert.matches("not a session", env.echoed[#env.echoed])
  end)

  it("s explains why it can't save a session that has no server", function()
    vim.cmd("Session")
    goto_entry("Sessions", "coding")
    env.feed("s")
    assert.matches("coding has no server", env.echoed[#env.echoed])
    assert.same({ '" fake session' }, vim.fn.readfile(sessman.session(env.project, "coding").file))
  end)

  it(":edit re-reads it", function()
    vim.cmd("Session")
    env.write_session(env.project, "later")
    vim.cmd("edit")
    goto_entry("Sessions", "later")
  end)
end)
