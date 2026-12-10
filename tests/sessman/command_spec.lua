local env = require("tests.helpers.env")

describe(":Session / :S", function()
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
  end)

  after_each(env.teardown)

  local function last_error()
    return env.echoed[#env.echoed]
  end

  it("without arguments opens the list, also as :S", function()
    vim.cmd("S")
    assert.equals("sessman://sessions", vim.api.nvim_buf_get_name(0))
  end)

  it_ssh("connect takes ssh://host, completed from ~/.ssh/config", function()
    env.hosts = { "myhost" }
    assert.is_truthy(vim.tbl_contains(sessman.complete("", "Session connect "), "ssh://myhost"))
    vim.cmd("Session connect ssh://myhost")
    assert.equals("ssh://myhost", connects[1].addr)
    assert.is_false(connects[1].stop)
  end)

  it(":Session {name} opens it: loads a saved one, goes to an open one", function()
    vim.cmd("Session coding")
    local sock = sessman.session(env.project, "coding").sock
    assert.equals(sock, connects[1].addr)
    vim.cmd("Session coding") -- open now: connects, starts nothing
    assert.equals(sock, connects[2].addr)
    vim.cmd("Session open coding")
    vim.cmd("Session connect coding") -- (older names of open)
    vim.cmd("Session load coding")
    assert.equals(5, #connects)
  end)

  it(":Session {name} asks before creating a session; :Session! doesn't", function()
    local asked = env.stub_confirm(2)
    vim.cmd("Session fresh")
    assert.same({ "Create session fresh in " .. vim.fn.fnamemodify(env.project, ":~") .. "?" }, asked)
    assert.equals(0, #connects)
    vim.cmd("Session! fresh")
    assert.equals(sessman.session(env.project, "fresh").sock, connects[1].addr)
  end)

  it(":Session {name} with more words is an error, not a guess", function()
    vim.cmd("Session coding extra")
    assert.matches("unknown subcommand 'coding'", last_error())
    assert.equals(0, #connects)
  end)

  it("says so when it's the current session", function()
    sessman.save("mine")
    vim.cmd("Session mine")
    assert.equals("Already in session mine", last_error())
    assert.equals(0, #connects)
  end)

  it(":Session - goes to the previous session", function()
    vim.cmd("S -")
    assert.matches("no previous session", last_error())
    vim.cmd("S new one")
    vim.cmd("S -")
    assert.equals(2, #connects)
  end)

  it("new creates, or goes to it if it exists", function()
    vim.cmd("Session new coding")
    assert.equals(sessman.session(env.project, "coding").sock, connects[1].addr)
    vim.cmd("Session new fresh")
    assert.equals(sessman.session(env.project, "fresh").sock, connects[2].addr)
  end)

  it("save names a plain nvim; save! overwrites", function()
    vim.cmd("Session save coding")
    assert.matches("add ! to override", last_error())
    vim.cmd("Session! save coding")
    assert.equals("coding", vim.g.sessman_session.name)
  end)

  it("stop and delete need an existing session", function()
    vim.cmd("Session stop nope")
    assert.matches("no session nope", last_error())
    vim.cmd("Session delete")
    assert.matches("argument required", last_error())
    env.stub_confirm(1)
    vim.cmd("Session delete coding")
    assert.equals(0, vim.fn.filereadable(sessman.session(env.project, "coding").file))
  end)

  it("new takes project:name; ':' always separates project and name", function()
    vim.fn.mkdir(env.root .. "/other", "p")
    vim.cmd("S new " .. env.root .. "/other:writing")
    assert.equals(sessman.session(env.root .. "/other", "writing").sock, connects[1].addr)
    sessman.save("a:b")
    assert.matches("unknown project: a", last_error())
  end)

  it("g:sessman_shada gives every session its own ShaDa", function()
    vim.g.sessman_shada = true
    vim.cmd("S save mine")
    vim.g.sessman_shada = nil
    local s = sessman.session(env.project, "mine")
    assert.equals(1, vim.fn.filereadable(s.shada))
    assert.equals(s.shada, vim.o.shadafile)
  end)

  it(":%S stop stops every other running session, asking once", function()
    vim.cmd("S new one")
    vim.cmd("S new two")
    local asked = env.stub_confirm(1)
    vim.cmd("%S stop")
    assert.same({ "Stop 2 servers?" }, asked)
    for _, s in ipairs(sessman.list()) do
      assert.is_true(not s.server or s.current, s.name .. " still running")
    end
  end)

  it("ignores a range with other subcommands (e.g. :'<,'> from visual mode)", function()
    vim.cmd("1,1S open coding")
    assert.equals(sessman.session(env.project, "coding").sock, connects[1].addr)
  end)

  it("rejects extra arguments", function()
    vim.cmd("Session open a b")
    assert.matches("too many arguments", last_error())
  end)

  describe("completion", function()
    local function complete(line)
      return vim.fn.getcompletion(line, "cmdline")
    end

    it("completes subcommands, then the sessions to open", function()
      assert.same({ "open", "new", "save", "stop", "delete", "-", "coding" }, complete("Session "))
      assert.same({ "save" }, complete("S sa"))
    end)

    it("completes the sessions each subcommand can act on", function()
      vim.cmd("S new fresh") -- open, never saved; coding is saved only
      assert.same({ "-", "coding", "fresh" }, complete("Session open "))
      assert.same({ "-", "coding", "fresh" }, complete("Session connect ")) -- (open's older name)
      assert.same({ "fresh" }, complete("vert Session stop "))
      assert.same({ "coding" }, complete("Session delete "))
      assert.same({ "coding" }, complete("Session save "))
      assert.same({}, complete("Session open coding "))
      assert.same({}, complete("Session coding "))
    end)

    it("completes directories for new", function()
      vim.fn.chdir(env.project)
      assert.same({ "sub/" }, complete("Session new s"))
    end)
  end)
end)
