# sessman.nvim

A session is a named workspace for a project: its windows, tabs, buffers, terminals and working directory. While it's open it keeps running in the background, so switching to it is instant and closing the terminal (or a crash of it) loses nothing. It's saved to a plain [`:mksession`](https://neovim.io/doc/user/starting.html#session-file) file, so it also comes back after a reboot.

**This is a project under development. Please, feel free to open issues or pull requests.**

One command, like fugitive's `:Git` (`:S` for short, like `:G`):

- `:Session thesis`: go to session `thesis`, whether it's open or only saved; if it doesn't exist, it offers to create it. `:Session open` picks one from a list.
- `:Session -`: back to the session you came from.
- `:Session`: the list of sessions, grouped by project, with which ones are open (a fugitive-style buffer, `g?` for its keys).
- `:Session save thesis`: give what you have here a name. In a session, it saves it as `thesis`, like `:saveas`.
- `:Session stop [name]`, `:%Session stop`, `:Session delete name`: close a session (its file stays), close all the others, delete one.

A session belongs to a project (found like LSP's `root_markers`, by default the git root), or is global (`global:notes`). Other projects' sessions are written `~/papers/thesis:writing`. With `vim.g.sessman_autosave = true`, saved sessions are kept up to date.

Terminals come back with the session, in their windows and in the directory they were in. A shell that was running htop runs htop again (programs not on a safe list are typed at the prompt for you to run), and an idle one shows its saved text. Plugins can restart their own; replent.nvim does this for its REPLs. On Linux with systemd, open sessions run in a scope of their own, so they survive a terminal emulator crash that takes its whole cgroup down. `:checkhealth sessman` shows what works on your system. See `:help sessman`.

Requires Neovim 0.12+ on a Unix-like system.

## Installation

```lua
vim.pack.add({ "https://github.com/urtzienriquez/sessman.nvim" })
```

No `setup()` needed. Optional:

```lua
vim.g.sessman_dir = vim.fn.expand("~/sessions") -- default: stdpath("data") .. "/session"
vim.g.sessman_root_markers = { ".git", "DESCRIPTION" } -- default: { ".git" }
vim.g.sessman_exclude = { "R-console" } -- buffers never written into session files (e.g. REPL consoles)
vim.g.sessman_autosave = true -- keep saved sessions up to date (default: false)
vim.g.sessman_scrollback = 2000 -- lines of text saved per terminal (default: 2000)
vim.g.sessman_shada = true -- every session gets its own ShaDa (default: false)
vim.keymap.set("n", "<leader>ss", "<Cmd>Session<CR>", { desc = "Sessions" })
vim.keymap.set("n", "<leader>so", "<Cmd>Session open<CR>", { desc = "Open a session" })
vim.keymap.set("n", "<leader>s-", "<Cmd>Session -<CR>", { desc = "Previous session" })
vim.keymap.set("n", "<leader>sw", "<Cmd>Session save<CR>", { desc = "Save session" })
```

## Credits

The server half is adapted from [servery.nvim](https://github.com/wurli/servery.nvim) (MIT).

## License

GNU General Public License v3.0 — see [LICENSE](LICENSE).
