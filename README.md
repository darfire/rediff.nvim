# rediff.nvim

Git diff skin for Neovim (0.10+). Shows the changes in the buffer you are
editing, inline or side by side, against any ref. The file stays fully editable.

- **Inline**: added and changed lines are highlighted in place. Removed lines are
  drawn as virtual lines, so the cursor never lands on them. Updates as you type.
- **Split**: a read-only base pane on the left, using Neovim's diff mode. Alignment
  uses filler lines, which the cursor also skips.
- Turning the diff off removes everything; the buffer is left untouched.
- The diff stays on as you move between files: any file you open in that window
  gets it too, in the same mode, until you turn it off there.

For review comments, see [xamine.nvim](../xamine.nvim), which works with rediff when both
are installed.

## Install

```lua
-- lazy.nvim
{ 'you/rediff.nvim', opts = {} }
-- or
require('rediff').setup()
```

## Commands

| Command | Action |
|---|---|
| `:Rediff` / `:Rediff toggle` | toggle the diff for this buffer (last mode used) |
| `:Rediff inline` / `split` | turn on, or switch to, a mode |
| `:Rediff off` | turn off |
| `:Rediff refresh` | reload the base version from git |
| `:Rediff next` / `prev` | jump to the next/previous changed block |
| `:Rediff ref` | pick the ref to diff against |
| `:Rediff ref HEAD` | uncommitted changes (default) |
| `:Rediff ref INDEX` | unstaged changes |
| `:Rediff ref <commit\|branch>` | any commit, branch or tag |
| `:Rediff ref merge-base:<branch>` | merge-base of HEAD and branch (PR-style) |

The ref is shared, so changing it refreshes every buffer that has a diff on.
Choosing a ref with `:Rediff ref` also turns the diff on (inline) in the
current buffer if it was off.

## Default keymaps

| Key | Action |
|---|---|
| `<leader>rd` | toggle diff |
| `<leader>ri` / `<leader>rs` | inline / split |
| `<leader>rr` | pick ref |
| `]h` / `[h` | next / previous hunk |

## Configuration

```lua
require('rediff').setup({
  default_mode = 'inline',      -- or 'split'
  ref = 'HEAD',
  algorithm = 'histogram',      -- vim.text.diff algorithm
  debounce = 100,               -- ms before re-rendering while typing
  statusline = true,            -- show the indicator if 'statusline' is unset
  signs = { add = '┃', change = '┃', delete = '▁', topdelete = '▔' },
  keymaps = { toggle = '<leader>rd', --[[ ... ]] next_hunk = ']h' },
  -- keymaps = false              -- no keymaps; set one to false to skip it
})
```

Highlight groups (all `default` links, so you can override them): `RediffAdd`,
`RediffChange`, `RediffDelete`, `RediffAddSign`, `RediffChangeSign`,
`RediffDeleteSign`.

## Statusline

While the diff is on, the statusline shows `[rediff i HEAD]`: the mode
(`i` inline, `s` split) and the ref. This is added automatically only if
`'statusline'` is unset (Neovim's default) or is xamine.nvim's default. With a
custom statusline, add the component yourself:

```lua
vim.o.statusline = "%f %m%=%{v:lua.require'rediff'.statusline()} %l,%c"
-- lualine
sections = { lualine_x = { function() return require('rediff').statusline() end } }
```

## API

For other plugins (all functions are on `require('rediff')`):

| Function | |
|---|---|
| `get_ref()` | current ref string |
| `set_ref(ref, { silent })` | change the ref; returns `false` if it doesn't resolve |
| `enable(buf, mode)` / `disable(buf)` / `toggle(buf)` | control the diff |
| `is_enabled(buf)` | whether the diff is on |
| `statusline(buf)` | `'[rediff i HEAD]'`, or `''` when off |

`User` autocmds:

| Pattern | `data` |
|---|---|
| `RediffToggle` | `{ buf, enabled, mode }` |
| `RediffRef` | `{ ref }` |

## Tests

```sh
nvim --headless -u NONE -l tests/run.lua
```

## Not yet

- Word-level highlighting inside changed lines
