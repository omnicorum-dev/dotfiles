# compile.nvim

Emacs' `M-x compile` for Neovim. You run a shell command, its output streams into a
`*compilation*` buffer, and every `file:line:col:` / `file:line:` in the output becomes a
location you can jump to. If the file is already open in a window, the jump goes to that window.

```
-*- mode: compilation; default-directory: "~/proj/" -*-
Compilation started at Sun Nov 29 14:35:00

make -k
cc -Wall -c bad.c
bad.c:2:7: warning: unused variable 'x'      <- <CR> jumps here
bad.c:3:10: error: 'y' undeclared

Compilation exited abnormally with code 2 at Sun Nov 29 14:35:01, duration 0.21 s
```

Requires Neovim 0.9+.

## Install

**lazy.nvim**, from a local folder:

```lua
{ dir = "~/path/to/compile.nvim", opts = {} }
```

**Without a plugin manager:** copy the folder to
`~/.local/share/nvim/site/pack/local/start/compile.nvim`.

`setup()` is optional. The commands work as soon as the plugin is on your runtimepath.

## Commands

| Command | What it does |
|---|---|
| `:Compile {cmd}` | Run `{cmd}` in the current working directory |
| `:Compile` | Prompt for a command, pre-filled with the last one |
| `:Recompile` | Re-run the last command in the directory it first ran in |
| `:CompileInterrupt` | Stop the running command |
| `:CompileNext` / `:CompilePrev` | Jump to the next/previous location from any window (Emacs `next-error`). Takes a count. |
| `:CompileFirst` | Jump to the first location |
| `:CompileOpen` | Show the compilation buffer again |
| `:CompileClose` | Close the compilation window (from any window) |
| `:CompileToggle` | Show it if hidden, close it if visible |
| `:CompileQuickfix` | Send all locations to the quickfix list |

## Keys in the compilation buffer

| Key | Action |
|---|---|
| `<CR>` / double-click | Jump to the location on this line |
| `]e` / `[e` | Move to the next/previous location line (no jump) |
| `r` | Recompile |
| `<C-c>` | Interrupt |
| `Q` | Send locations to quickfix |
| `q` | Close the window |

Suggested global maps:

```lua
vim.keymap.set("n", "<leader>cc", "<cmd>Compile<cr>")
vim.keymap.set("n", "<leader>cr", "<cmd>Recompile<cr>")
vim.keymap.set("n", "]c", "<cmd>CompileNext<cr>")
vim.keymap.set("n", "[c", "<cmd>CompilePrev<cr>")
```

## How jumping picks a window

1. If a window on the current tab is already showing the file, it jumps there.
2. Otherwise, if one on another tab is showing it, it switches to that tab (`search_all_tabs`).
3. Otherwise the file opens in the current window (if it's a normal window) or the window
   you were in before the compilation window. If neither works, it splits a new window.

Relative paths are resolved against the directory the command ran in. The plugin follows
make's `Entering directory '…'` / `Leaving directory '…'` messages, so `make -C sub` and
recursive makes resolve correctly. Each jump is added to the jumplist, so `<C-o>` takes you back.

## Recognised formats

- `file:line:col` (gcc, clang, rustc's `-->`, tsc, eslint, Go, Node stack traces …)
- `file:line:` (Go, grep -n, make recipes …); the trailing colon is required so `host:8080` doesn't match
- `File "file", line N` (Python tracebacks)
- `file(line,col):` / `file(line):` (MSVC)
- `C:\path\file:line:col` (Windows paths)

The file name is coloured by severity: error, warning, or info, guessed from the words after it.
ANSI colour codes and `\r` progress-bar redraws are stripped from the output.

## Configuration

These are the defaults:

```lua
require("compile").setup({
  default_command = "make -k ",
  direction = "horizontal",    -- "horizontal" | "vertical" | "auto"
  size = nil,                  -- rows (horizontal) or columns (vertical);
                               -- nil = 15 rows / 40% of the width
  auto_columns = 160,          -- "auto" goes vertical at this width or wider
  split = nil,                 -- raw Ex command, overrides direction/size
  focus = true,                -- move the cursor into the window on :Compile
  follow = true,               -- keep scrolling while the cursor is on the last line
  search_all_tabs = true,
  notify = true,               -- notify on finish when the window is hidden
  env = nil,                   -- e.g. { TERM = "dumb" }
  merge_stderr = true,         -- keep stdout/stderr lines in order
  extra_matchers = {},         -- your own patterns, tried first
  matchers = nil,              -- replace the built-ins entirely
  keymaps = {
    jump = "<CR>", next = "]e", prev = "[e",
    recompile = "r", interrupt = "<C-c>", quickfix = "Q", close = "q",
  },
})
```

Adding a format: a matcher is a Lua pattern plus the indexes of its captures.

```lua
extra_matchers = {
  -- "at foo.zig line 12"
  { pattern = "at (%S+) line (%d+)", file = 1, line = 2 },
},
```

Highlight groups (all `default`-linked, so your colourscheme can override them):
`CompileError`, `CompileWarning`, `CompileInfo`, `CompileLineNr`, `CompileHeader`,
`CompileCommand`, `CompileSuccess`, `CompileFailure`, `CompileCurrent`.

## Tests

```sh
nvim --headless -l tests/run.lua
```
