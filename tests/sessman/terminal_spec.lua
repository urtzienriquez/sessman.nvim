local env = require("tests.helpers.env")

local function wait_for(pred, ms)
  return vim.wait(ms or 3000, pred, 20)
end

local function buf_text(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

local function terminal_bufs()
  return vim.tbl_filter(function(b)
    return vim.bo[b].buftype == "terminal"
  end, vim.api.nvim_list_bufs())
end

--- Start a terminal in the current window, printing `marker` first.
local function open_terminal(cmd)
  vim.cmd.enew()
  vim.fn.jobstart(cmd, { term = true })
  return vim.api.nvim_get_current_buf()
end

--- Forget everything, as a fresh server would, then load the session file.
--- (It keeps g:sessman_session, as the server of that session does.)
local function reload(file)
  for _, b in ipairs(terminal_bufs()) do
    vim.fn.jobstop(vim.bo[b].channel)
  end
  vim.cmd("silent! tabonly! | silent! only! | enew! | silent! %bwipeout!")
  vim.cmd("source " .. vim.fn.fnameescape(file))
end

describe("terminals", function()
  local sessman, terminal

  before_each(function()
    env.setup()
    vim.cmd("runtime plugin/sessman.lua")
    sessman = env.fresh("sessman")
    terminal = env.fresh("sessman.terminal")
    vim.g.sessman_autosave = nil
    vim.g.sessman_scrollback = nil
  end)

  after_each(function()
    for _, b in ipairs(terminal_bufs()) do
      pcall(vim.fn.jobstop, vim.bo[b].channel)
    end
    vim.g.sessman_autosave = nil
    vim.g.sessman_load_error = nil
    env.teardown()
  end)

  it("are recorded beside the session: command, current cwd, scrollback", function()
    local buf = open_terminal({ "sh", "-c", "echo marker-one; cd sub && exec sleep 100" })
    assert.is_true(wait_for(function()
      return buf_text(buf):find("marker-one", 1, true) ~= nil
    end))
    assert.is_true(wait_for(function()
      local pid = vim.fn.jobpid(vim.bo[buf].channel)
      return vim.uv.fs_readlink("/proc/" .. pid .. "/cwd") == env.project .. "/sub"
    end))
    sessman.save("mine")
    local file = sessman.current().file
    local json, dir = terminal.sidecar(file)
    local data = vim.json.decode(table.concat(vim.fn.readfile(json), "\n"))
    assert.equals(1, #data.terminals)
    assert.same({ "sleep", "100" }, data.terminals[1].cmd)
    assert.equals(env.project .. "/sub", data.terminals[1].cwd)
    assert.matches("marker%-one", table.concat(vim.fn.readfile(dir .. "/1.txt"), "\n"))

    local session = table.concat(vim.fn.readfile(file), "\n")
    assert.is_nil(session:find("term://", 1, true))
    assert.truthy(session:find("sessman://terminal/1", 1, true))
    -- The terminal is back in its window, no placeholder left over
    assert.equals(buf, vim.api.nvim_get_current_buf())
    assert.is_nil(env.find_buf(terminal.prefix .. "1"))
  end)

  it("come back in their window, after their scrollback", function()
    open_terminal({ "sh", "-c", "echo marker-two; exec sleep 100" })
    assert.is_true(wait_for(function()
      return buf_text(0):find("marker-two", 1, true) ~= nil
    end))
    vim.cmd("vsplit " .. vim.fn.fnameescape(env.project .. "/a.txt"))
    vim.wo.number = true
    vim.o.number = true
    sessman.save("mine")
    local file = sessman.current().file

    reload(file)
    assert.equals(2, #vim.api.nvim_list_wins())
    local terms = terminal_bufs()
    assert.equals(1, #terms)
    local buf = terms[1]
    assert.equals(buf, vim.api.nvim_win_get_buf(vim.fn.win_getid(2)))
    assert.is_true(wait_for(function()
      local text = buf_text(buf)
      return text:find("marker-two", 1, true) and text:find("restored", 1, true)
    end))
    assert.matches("^term://.*//%d+:sleep 100$", vim.api.nvim_buf_get_name(buf))
    -- TermOpen ran, in its window: Nvim's terminal defaults are set
    assert.is_false(vim.bo[buf].modifiable)
    assert.is_false(vim.wo[vim.fn.win_getid(2)].number)
    assert.equals(-1, vim.fn.jobwait({ vim.bo[buf].channel }, 0)[1])
    -- No stray buffers: neither placeholders nor term:// leftovers
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      local name = vim.api.nvim_buf_get_name(b)
      assert.is_false(name:find("sessman://terminal/", 1, true) ~= nil, name)
      assert.is_true(b == buf or not name:match("^term://"), name)
    end
  end)

  it("come back in a server started from the session", function()
    open_terminal({ "sh", "-c", "echo marker-three; exec sleep 100" })
    assert.is_true(wait_for(function()
      return buf_text(0):find("marker-three", 1, true) ~= nil
    end))
    sessman.save("mine")
    -- The same files as another session, that has no server yet
    local mine = sessman.current()
    local other = sessman.session(env.project, "other")
    local json, dir = terminal.sidecar(mine.file)
    local ojson, odir = terminal.sidecar(other.file)
    vim.fn.writefile(vim.fn.readfile(mine.file), other.file)
    vim.fn.writefile(vim.fn.readfile(json), ojson)
    vim.fn.mkdir(odir, "p")
    vim.fn.writefile(vim.fn.readfile(dir .. "/1.txt"), odir .. "/1.txt")

    env.stub_connect()
    sessman.load("other")
    local remote = [[(function()
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        if vim.bo[b].buftype == "terminal" then
          return table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), "\n")
        end
      end
      return ""
    end)()]]
    assert.is_true(wait_for(function()
      local text = env.remote(other.sock, remote)
      return text:find("marker-three", 1, true) and text:find("restored", 1, true)
    end, 5000))
  end)

  it("a plain term:// shell is restarted where it was", function()
    vim.cmd.terminal()
    local buf = vim.api.nvim_get_current_buf()
    sessman.save("mine")
    local data = vim.json.decode(table.concat(vim.fn.readfile((terminal.sidecar(sessman.current().file))), "\n"))
    assert.equals(env.project, data.terminals[1].cwd)
    assert.is_truthy(data.terminals[1].cmd)
    vim.fn.jobstop(vim.bo[buf].channel)
  end)

  describe("with a program in the foreground of a shell", function()
    local it_bash = vim.fn.executable("bash") == 1 and it or pending

    --- An interactive shell running `line`, saved as session "mine".
    local function save_running(line)
      local buf = open_terminal({ "bash", "--norc", "--noprofile", "-i" })
      vim.wait(500)
      vim.api.nvim_chan_send(vim.bo[buf].channel, line .. "\r")
      assert.is_true(wait_for(function()
        return #vim.api.nvim_get_proc_children(vim.fn.jobpid(vim.bo[buf].channel)) > 0
      end))
      vim.wait(200)
      sessman.save("mine")
      return sessman.current().file
    end

    local function shell_children()
      local buf = terminal_bufs()[1]
      local pid = vim.fn.jobpid(vim.bo[buf].channel)
      return vim.tbl_map(function(c)
        return table.concat(vim.split(io.open("/proc/" .. c .. "/cmdline"):read("*a"), "\0", { trimempty = true }), " ")
      end, vim.api.nvim_get_proc_children(pid)),
        buf
    end

    after_each(function()
      vim.g.sessman_programs = nil
    end)

    it_bash("records the program, not the program's screen as scrollback", function()
      local file = save_running("sleep 100 | cat")
      local json, dir = terminal.sidecar(file)
      local entry = vim.json.decode(table.concat(vim.fn.readfile(json), "\n")).terminals[1]
      assert.equals("bash", vim.fs.basename(entry.cmd[1]))
      assert.same({ { "sleep", "100" }, { "cat" } }, entry.foreground)
      assert.is_nil(vim.uv.fs_stat(dir .. "/1.txt"))
    end)

    it_bash("runs it again in the restored shell, if allowed", function()
      vim.g.sessman_programs = { "sleep", "cat" }
      reload(save_running("sleep 100 | cat"))
      assert.is_true(wait_for(function()
        local children = shell_children()
        return vim.tbl_contains(children, "sleep 100") and vim.tbl_contains(children, "cat")
      end))
    end)

    it_bash("else only types it at the prompt", function()
      reload(save_running("sleep 100"))
      local _, buf = shell_children()
      assert.is_true(wait_for(function()
        return buf_text(buf):find("sleep 100", 1, true) ~= nil
      end))
      vim.wait(300)
      assert.same({}, (shell_children()))
    end)
  end)

  it("b:sessman_restore lets a plugin restart its own terminal", function()
    open_terminal({ "sleep", "100" })
    vim.b.sessman_restore = "vim.g.restored_with = {ctx.cwd, ctx.name}; ctx.start({'sh','-c','echo from-hook; exec sleep 100'})"
    local name = vim.api.nvim_buf_get_name(0)
    sessman.save("mine")
    reload(sessman.current().file)
    assert.same({ env.project, name }, vim.g.restored_with)
    local buf = terminal_bufs()[1]
    assert.is_true(wait_for(function()
      return buf_text(buf):find("from-hook", 1, true) ~= nil
    end))
    vim.g.restored_with = nil
  end)

  it("a failing command is reported in its window", function()
    sessman.save("mine")
    local file = sessman.current().file
    local json = terminal.sidecar(file)
    vim.fn.writefile({ vim.json.encode({ version = 1, terminals = { { id = 1, name = "x", listed = true, restore = "error('boom')" } } }) }, json)
    vim.fn.writefile({ "edit sessman://terminal/1", "doautoall SessionLoadPost" }, file)
    vim.cmd("source " .. vim.fn.fnameescape(file))
    assert.matches("boom", buf_text(0))
    assert.matches("boom", env.echoed[#env.echoed])
  end)

  it("g:sessman_exclude still leaves a terminal out", function()
    vim.g.sessman_exclude = { "term://*" }
    open_terminal({ "sleep", "100" })
    sessman.save("mine")
    assert.is_nil(vim.uv.fs_stat((terminal.sidecar(sessman.current().file))))
    vim.g.sessman_exclude = nil
  end)

  it("are removed with the session", function()
    local s = env.write_session(env.project, "old")
    local json, dir = terminal.sidecar(s.file)
    vim.fn.writefile({ "{}" }, json)
    vim.fn.mkdir(dir, "p")
    vim.fn.writefile({ "x" }, dir .. "/1.txt")
    env.stub_confirm(1)
    sessman.delete(sessman.resolve("old", sessman.list()))
    assert.is_nil(vim.uv.fs_stat(s.file))
    assert.is_nil(vim.uv.fs_stat(json))
    assert.is_nil(vim.uv.fs_stat(dir))
  end)
end)

describe("autosave", function()
  local sessman

  before_each(function()
    env.setup()
    sessman = env.fresh("sessman")
  end)

  after_each(function()
    vim.g.sessman_autosave = nil
    vim.g.sessman_load_error = nil
    env.teardown()
  end)

  local function saved()
    return table.concat(vim.fn.readfile(sessman.current().file), "\n")
  end

  it("is off unless g:sessman_autosave is set", function()
    sessman.save("mine")
    vim.cmd.edit(env.project .. "/later.txt")
    sessman.autosave()
    assert.is_nil(saved():find("later.txt", 1, true))
  end)

  it("saves a session that has a file, quietly", function()
    vim.g.sessman_autosave = true
    sessman.autosave() -- plain nvim: nothing to do
    sessman.save("mine")
    local n = #env.echoed
    vim.cmd.edit(env.project .. "/later.txt")
    sessman.autosave()
    assert.truthy(saved():find("later.txt", 1, true))
    assert.equals(n, #env.echoed)
  end)

  it("happens soon after the layout changes", function()
    vim.g.sessman_autosave = true
    sessman.save("mine")
    vim.cmd.split(env.project .. "/later.txt")
    assert.is_true(vim.wait(4000, function()
      return saved():find("later.txt", 1, true) ~= nil
    end, 50))
  end)

  it("never overwrites a session that failed to load", function()
    vim.g.sessman_autosave = true
    env.write_session(env.project, "broken", { "let g:before = 1", "nosuchcommand", "let g:after = 1" })
    vim.g.sessman_session = { project = env.project, name = "broken" }
    sessman.load_file()
    assert.equals(1, vim.g.before)
    assert.equals(1, vim.g.after) -- goes on, like :source
    assert.matches("E492", vim.g.sessman_load_error)
    sessman.autosave()
    assert.truthy(saved():find("nosuchcommand", 1, true))
    sessman.save() -- by hand it may, and that ends it
    assert.is_nil(vim.g.sessman_load_error)
    vim.g.before, vim.g.after = nil, nil
  end)
end)
