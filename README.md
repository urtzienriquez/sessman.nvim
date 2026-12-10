# sessman.nvim

A session is a named layout of a project: its windows, tabs, buffers, terminals and working directory, saved to a plain [`:mksession`](https://neovim.io/doc/user/starting.html#session-file) file. A project can have several sessions (writing, review, debugging...), and you switch between them in place.

**This is a project under development. Please, feel free to open issues or pull requests.**

One command, like fugitive's `:Git` (`:S` for short, like `:G`):

- `:Session review`: switch to session `review` of this project; if it doesn't exist, it offers to create it. `:Session open` picks one from a list.
- `:Session -`: back to the session you came from.
- `:Session`: the list of this project's sessions (a fugitive-style buffer, `g?` for its keys).
- `:Session save writing`: give what you have here a name. In a session, it saves it as `writing`, like `:saveas`.
- `:Session project`: move to another project, picked from the projects you have sessions in, your own list (`vim.g.sessman_projects`) and [zoxide](https://github.com/ajeetdsouza/zoxide)'s directories. It loads the session you used there last. `:Session project ~/papers/thesis` (with completion) and `:Session project -` (back) work too.
- `:Session new name`, `:Session delete name`: start an empty session, delete one.

An nvim works on one project at a time: the root of the directory it started in (found like LSP's `root_markers`, by default the git root), until you move it with `:Session project`. `:cd` doesn't change it, so you can move around inside the project freely. To keep two projects running side by side, use two nvims and Neovim's [`:connect`](https://neovim.io/doc/user/remote.html) (also over ssh) or a picker like fzf-lua's `serverlist`.

Switching away from unsaved changes is refused unless you add `!`. With `vim.g.sessman_autosave = true`, sessions are kept up to date (also when you switch away); with `vim.g.sessman_autoload = true`, a plain `nvim` in a project loads the session you used there last.

Terminals come back with the session, in their windows and in the directory they were in. A shell that was running htop runs htop again (programs not on a safe list are typed at the prompt for you to run), and an idle one shows its saved text. Plugins can restart their own; replent.nvim does this for its REPLs. `:checkhealth sessman` shows what works on your system. See `:help sessman`.

Requires Neovim 0.12+ on a Unix-like system.

## Installation

```lua
vim.pack.add({ "https://github.com/urtzienriquez/sessman.nvim" })
```

No `setup()` needed. Optional:

```lua
vim.g.sessman_dir = vim.fn.expand("~/sessions") -- default: stdpath("data") .. "/session"
vim.g.sessman_root_markers = { ".git", "DESCRIPTION" } -- default: { ".git" }
vim.g.sessman_autosave = true -- keep saved sessions up to date (default: false)
vim.g.sessman_autoload = true -- a plain `nvim` loads the project's last session (default: false)
vim.g.sessman_projects = { "~/Documents/GitHub/*" } -- more projects for :Session project (also a function)
vim.g.sessman_exclude = { "R-console" } -- never in session files, kept when switching (e.g. REPL consoles)
vim.g.sessman_scrollback = 2000 -- lines of text saved per terminal (default: 2000)
vim.g.sessman_shada = true -- every session gets its own ShaDa (default: false)
vim.keymap.set("n", "<leader>ss", "<Cmd>Session<CR>", { desc = "Sessions" })
vim.keymap.set("n", "<leader>so", "<Cmd>Session open<CR>", { desc = "Switch session" })
vim.keymap.set("n", "<leader>s-", "<Cmd>Session -<CR>", { desc = "Previous session" })
vim.keymap.set("n", "<leader>sw", "<Cmd>Session save<CR>", { desc = "Save session" })
vim.keymap.set("n", "<leader>sp", "<Cmd>Session project<CR>", { desc = "Switch project" })
```

## Upgrading from the server version

Earlier versions also ran one Nvim server per session. That's now left to Neovim and your picker. Project session files load as before; global sessions are no longer listed (their files stay in `global/`). See `:help sessman-migrating`.

## License

GNU General Public License v3.0 — see [LICENSE](LICENSE).
