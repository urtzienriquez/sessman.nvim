local env = require("tests.helpers.env")

describe("sessman://sessions", function()
  local sessman, connects, P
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
    P = vim.fn.fnamemodify(env.project, ":~") -- the project's group title
  end)

  after_each(function()
    vim.g.sessman_autosave = nil
    env.teardown()
  end)

  local function lines()
    return vim.api.nvim_buf_get_lines(0, 0, -1, false)
  end

  --- The entries of group `title` as "name  details" (columns squeezed), or
  --- nil if it isn't shown.
  local function group(title)
    local out
    for _, line in ipairs(lines()) do
      if out then
        if line == "" then
          break
        end
        out[#out + 1] = (line:gsub("^  ", ""):gsub("%s%s+", "  "))
      elseif line == title then
        out = {}
      end
    end
    return out
  end

  --- Put the cursor on the entry `name` of group `title`.
  local function goto_entry(title, name)
    local inside = false
    for i, line in ipairs(lines()) do
      if line == title then
        inside = true
      elseif inside and line == "" then
        break
      elseif inside and (line .. "  "):find("^  " .. vim.pesc(name) .. "  ") then
        return vim.api.nvim_win_set_cursor(0, { i, 0 })
      end
    end
    error(("no %s in %s"):format(name, title))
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

  it("shows headers; this nvim without a session is under Unnamed", function()
    vim.cmd("Session")
    assert.equals("sessman", vim.bo.filetype)
    assert.equals("nofile", vim.bo.buftype)
    assert.is_false(vim.bo.modifiable)
    local l = lines()
    assert.equals("Session: (unnamed)", l[1])
    assert.equals("Project: " .. P, l[2])
    assert.equals("Help:    g?", l[3])
    assert.equals("", l[4])
    assert.same({ P .. "  here" }, group("Unnamed"))
  end)

  it("re-reading it (:edit) adds no second set of autocmds", function()
    vim.cmd("Session")
    local buf = vim.api.nvim_get_current_buf()
    local function count()
      return #vim.api.nvim_get_autocmds({ group = "sessman_buffer_" .. buf })
    end
    local n = count()
    vim.cmd("edit")
    vim.cmd("edit")
    assert.equals(n, count())
  end)

  it("groups sessions by project: the one you are in first, global last", function()
    vim.fn.mkdir(env.root .. "/aaa", "p")
    env.write_session(env.root .. "/aaa", "x")
    env.write_session(env.project, "review")
    vim.cmd("Session")
    local titles = vim.tbl_filter(function(l)
      return l ~= "" and not l:find("^ ") and not l:find("^%a+: ")
    end, lines())
    assert.same({ P, vim.fn.fnamemodify(env.root .. "/aaa", ":~"), "global", "Unnamed" }, titles)
    assert.same({ "coding  just now", "review  just now" }, group(P))
    assert.same({ "notes  just now" }, group("global"))
  end)

  it("says which sessions are open, and which were never saved", function()
    sessman.go("coding")
    sessman.new("fresh")
    vim.cmd("Session")
    assert.same({ "coding  open, just now", "fresh  open, not saved" }, group(P))
    assert.same({ "notes  just now" }, group("global"))
  end)

  it("with autosave, an open session shows no save time", function()
    vim.g.sessman_autosave = true
    sessman.save("mine")
    vim.cmd("Session")
    assert.equals("Session: mine  (autosave)", lines()[1])
    assert.same({ "coding  just now", "mine  here" }, group(P))
  end)

  it("marks a session whose project folder is gone", function()
    env.write_session(env.root .. "/gone", "old")
    vim.cmd("Session")
    assert.same({ "old  folder gone, just now" }, group(vim.fn.fnamemodify(env.root .. "/gone", ":~")))
  end)

  it("lists other unnamed nvims by their directory", function()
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
    assert.same({ P .. "  here", P .. "/sub" }, group("Unnamed"))
  end)

  it("once saved, this nvim is listed by its name", function()
    sessman.save("mine")
    sessman.go("coding")
    local s = sessman.resolve("coding", sessman.list())
    env.remote(s.sock, "vim.fn.chdir('sub')")
    vim.cmd("Session")
    assert.equals("Session: mine", lines()[1])
    assert.same({ "coding  open, just now, in sub/", "mine  here, just now" }, group(P))
    assert.is_nil(group("Unnamed"))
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

  it_ssh("lists ~/.ssh/config hosts under ssh; <CR> connects", function()
    env.hosts = { "myhost" }
    vim.cmd("Session")
    assert.same({ "ssh://myhost" }, group("ssh"))
    goto_entry("ssh", "ssh://myhost")
    env.feed("<CR>")
    assert.equals("ssh://myhost", connects[1].addr)
    assert.is_false(connects[1].stop)
  end)

  it("lists a detached remote-ssh session under ssh", function()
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
    assert.same({ "ssh://myhost  detached" }, group("ssh"))
  end)

  it("<CR> opens the session under the cursor", function()
    vim.cmd("Session")
    goto_entry(P, "coding")
    env.feed("<CR>")
    assert.equals(sessman.session(env.project, "coding").sock, connects[1].addr)
    assert.same({ "coding  open, just now" }, group(P))
  end)

  it("X stops and D deletes", function()
    sessman.go("coding")
    vim.cmd("Session")
    env.stub_confirm(1)
    goto_entry(P, "coding")
    env.feed("X")
    assert.same({ "coding  just now" }, group(P))
    env.feed("D")
    assert.is_nil(group(P))
    assert.same({ "notes  just now" }, group("global"))
  end)

  it("visual X stops and visual D deletes the selected ones", function()
    sessman.new("fresh")
    sessman.new("other")
    vim.cmd("Session")
    local asked = env.stub_confirm(1)
    goto_entry(P, "fresh")
    env.feed("VjX") -- fresh and other
    assert.equals("Stop 2 servers?", asked[1])
    assert.is_nil(sessman.resolve("fresh", sessman.list()).server)
    assert.is_nil(sessman.resolve("other", sessman.list()).server)

    goto_entry(P, "coding")
    env.feed("VjjD") -- coding, and fresh and other: never saved, nothing to delete
    assert.equals("Delete session coding?", asked[2])
    assert.equals(0, vim.fn.filereadable(sessman.session(env.project, "coding").file))
  end)

  it("s saves an open session", function()
    sessman.new("fresh")
    vim.cmd("Session")
    goto_entry(P, "fresh")
    env.feed("s")
    local s = sessman.session(env.project, "fresh")
    assert.is_true(vim.wait(2000, function()
      return vim.fn.filereadable(s.file) == 1
    end, 10))
  end)

  it("s asks before overwriting a saved session", function()
    sessman.go("coding") -- open, and saved as '" fake session'
    local s = sessman.session(env.project, "coding")
    vim.cmd("Session")
    local asked = env.stub_confirm(2) -- No
    goto_entry(P, "coding")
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
    assert.matches("coding", vim.api.nvim_get_current_line())
    env.feed(")")
    assert.matches("fresh", vim.api.nvim_get_current_line())
    env.feed(")")
    assert.matches("notes", vim.api.nvim_get_current_line())
    env.feed("(")
    assert.matches("fresh", vim.api.nvim_get_current_line())
    env.feed("]]")
    assert.equals("global", vim.api.nvim_get_current_line())
    env.feed("[[")
    assert.equals(P, vim.api.nvim_get_current_line())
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
    goto_entry(P, "coding")
  end)

  it("co/cn/cs<Space> start :Session open/new/save", function()
    vim.cmd("Session")
    assert.equals(":Session open ", vim.fn.maparg("co<Space>", "n"))
    assert.equals(":Session new ", vim.fn.maparg("cn<Space>", "n"))
    assert.equals(":Session save ", vim.fn.maparg("cs<Space>", "n"))
    assert.equals("", vim.fn.maparg("cl<Space>", "n"))
    assert.equals("", vim.fn.maparg("S", "n"))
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

  it("s on this unnamed nvim starts :Session save", function()
    vim.cmd("Session")
    goto_entry("Unnamed", P)
    env.feed("smine<CR>") -- as typed, or in a macro
    local s = sessman.session(env.project, "mine")
    assert.equals(1, vim.fn.filereadable(s.file))
    assert.equals("mine", vim.g.sessman_session.name)
  end)

  it("D on an unnamed nvim says it's not a session", function()
    vim.cmd("Session")
    goto_entry("Unnamed", P)
    env.feed("D")
    assert.matches("not a session", env.echoed[#env.echoed])
  end)

  it("s explains why it can't save a session that isn't open", function()
    vim.cmd("Session")
    goto_entry(P, "coding")
    env.feed("s")
    assert.matches("coding isn't open", env.echoed[#env.echoed])
    assert.same({ '" fake session' }, vim.fn.readfile(sessman.session(env.project, "coding").file))
  end)

  it(":edit re-reads it", function()
    vim.cmd("Session")
    env.write_session(env.project, "later")
    vim.cmd("edit")
    goto_entry(P, "later")
  end)
end)
