-- Per-test sandbox: temp session dir and a project dir (a git root), which is
-- this nvim's project.
local M = {}

local originals = {
  echo = vim.api.nvim_echo,
  confirm = vim.fn.confirm,
}

--- Resolve symlinks (e.g. /tmp on some systems) so paths compare equal to
--- what getcwd() returns.
local function realpath(p)
  return vim.uv.fs_realpath(p) or p
end

function M.fresh(mod)
  package.loaded[mod] = nil
  return require(mod)
end

function M.setup()
  M.root = realpath(vim.fn.tempname())
  vim.fn.mkdir(M.root, "p")
  M.root = realpath(M.root)
  M.project = M.root .. "/project"
  vim.fn.mkdir(M.project .. "/sub", "p")
  vim.fn.mkdir(M.project .. "/.git", "p")
  vim.g.sessman_dir = M.root .. "/sessions"
  vim.g.sessman_session = nil
  vim.g.sessman_previous = nil
  vim.g.sessman_load_error = nil
  vim.g.sessman_project = nil
  vim.g.sessman_previous_project = nil
  vim.g.sessman_projects = nil
  -- The real zoxide's directories mustn't show up in tests
  vim.g.sessman_zoxide = false

  M.cwd = vim.fn.getcwd()
  vim.fn.chdir(M.project)
  -- As if nvim had started here
  M.saved_cwd = vim.g.sessman_cwd
  vim.g.sessman_cwd = M.project

  M.echoed = {}
  vim.api.nvim_echo = function(chunks, ...)
    M.echoed[#M.echoed + 1] = chunks[1][1]
    return originals.echo(chunks, ...)
  end
  return M
end

function M.teardown()
  pcall(vim.api.nvim_del_augroup_by_name, "sessman_session")
  vim.api.nvim_echo = originals.echo
  vim.fn.confirm = originals.confirm
  vim.g.sessman_session = nil
  vim.g.sessman_previous = nil
  vim.g.sessman_load_error = nil
  vim.g.sessman_project = nil
  vim.g.sessman_previous_project = nil
  vim.g.sessman_projects = nil
  vim.g.sessman_zoxide = nil
  vim.g.sessman_dir = nil
  vim.g.sessman_cwd = M.saved_cwd
  vim.o.shadafile = "NONE"

  pcall(vim.cmd, "silent! tabonly!")
  pcall(vim.cmd, "silent! only!")
  pcall(vim.cmd, "silent! %bwipeout!")
  vim.fn.chdir(M.cwd)
  vim.fn.delete(M.root, "rf")
end

--- Write a fake saved session of the project.
---@param name string
---@param lines? string[]
function M.write_session(name, lines)
  local s = require("sessman").session(M.project, name)
  vim.fn.mkdir(vim.fs.dirname(s.file), "p")
  vim.fn.writefile(lines or { '" fake session' }, s.file)
  return s
end

---@param answer integer 1 = Yes
function M.stub_confirm(answer)
  local calls = {}
  vim.fn.confirm = function(msg)
    calls[#calls + 1] = msg
    return answer
  end
  return calls
end

function M.find_buf(name)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_get_name(buf) == name then
      return buf
    end
  end
end

--- Names (tails) of the listed buffers, sorted.
function M.listed()
  local out = {}
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.bo[b].buflisted and vim.api.nvim_buf_get_name(b) ~= "" then
      out[#out + 1] = vim.fs.basename(vim.api.nvim_buf_get_name(b))
    end
  end
  table.sort(out)
  return out
end

function M.feed(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "mx", false)
end

return M
