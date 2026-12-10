-- Side-by-side diff: a read-only base buffer next to the live buffer, using
-- Neovim's diff mode. Alignment uses filler lines, which the cursor skips.
local M = {}

local function set_lines(buf, lines)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
end

-- Opens the base pane to the left of `win`. `on_close` runs if the user
-- closes the base pane on their own.
function M.open(win, base, name, on_close)
  local src = vim.api.nvim_win_get_buf(win)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  pcall(vim.api.nvim_buf_set_name, buf, name)
  set_lines(buf, base)
  vim.bo[buf].filetype = vim.bo[src].filetype

  vim.api.nvim_set_current_win(win)
  vim.cmd('leftabove vsplit')
  local base_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(base_win, buf)
  vim.cmd('diffthis')
  vim.api.nvim_set_current_win(win)
  vim.cmd('diffthis')

  local view = { win = win, base_win = base_win, buf = buf }
  vim.api.nvim_create_autocmd('BufWipeout', {
    buffer = buf,
    once = true,
    callback = function()
      if not view.closing then
        vim.schedule(function()
          M.close(view)
          on_close()
        end)
      end
    end,
  })
  return view
end

function M.update(view, base)
  if vim.api.nvim_buf_is_valid(view.buf) then
    set_lines(view.buf, base)
    vim.fn.win_execute(view.win, 'diffupdate')
  end
end

function M.close(view)
  view.closing = true
  if vim.api.nvim_win_is_valid(view.win) then
    vim.fn.win_execute(view.win, 'diffoff')
  end
  if vim.api.nvim_win_is_valid(view.base_win) and #vim.api.nvim_list_wins() > 1 then
    vim.api.nvim_win_close(view.base_win, true)
  end
  if vim.api.nvim_buf_is_valid(view.buf) then
    vim.api.nvim_buf_delete(view.buf, { force = true })
  end
end

return M
