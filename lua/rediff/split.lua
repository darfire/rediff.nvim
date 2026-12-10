-- Side-by-side diff: a read-only base buffer next to the live buffer, using
-- Neovim's diff mode. Alignment uses filler lines, which the cursor skips.
-- Diff mode aligns by line, so when lines wrap we pad the shorter side with
-- virtual lines to keep both panes in step on screen.
local M = {}

M.ns = vim.api.nvim_create_namespace('rediff_split_pad')

local function set_lines(buf, lines)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
end

-- Screen layout of a diff window as a list of slots: diff filler (1 row each)
-- or a buffer line with the number of rows its text wraps to.
local function slots(win)
  local out = {}
  vim.api.nvim_win_call(win, function()
    local n = vim.api.nvim_buf_line_count(0)
    for l = 1, n + 1 do
      for _ = 1, vim.fn.diff_filler(l) do
        out[#out + 1] = { height = 1 }
      end
      if l <= n then
        local h = vim.api.nvim_win_text_height(win, { start_row = l - 1, end_row = l - 1 })
        out[#out + 1] = { line = l, height = h.all - h.fill }
      end
    end
  end)
  return out
end

local function pad(buf, line, rows, above)
  local virt = {}
  for i = 1, rows do
    virt[i] = { { '', 'Normal' } }
  end
  vim.api.nvim_buf_set_extmark(buf, M.ns, line - 1, 0, { virt_lines = virt, virt_lines_above = above })
end

function M.align(view)
  local wins = { view.base_win, view.win }
  for _, w in ipairs(wins) do
    if not vim.api.nvim_win_is_valid(w) then
      return
    end
  end
  local bufs = { view.buf, vim.api.nvim_win_get_buf(view.win) }
  for _, b in ipairs(bufs) do
    vim.api.nvim_buf_clear_namespace(b, M.ns, 0, -1)
  end
  if not (vim.wo[wins[1]].wrap or vim.wo[wins[2]].wrap) then
    return
  end
  vim.fn.win_execute(view.win, 'diffupdate')
  local s = { slots(wins[1]), slots(wins[2]) }
  if #s[1] ~= #s[2] then
    return
  end
  local rows = { 0, 0 }
  local last = { nil, nil }
  for i = 1, #s[1] do
    local a, b = s[1][i], s[2][i]
    -- Both sides start a real line here: line them up on screen.
    if a.line and b.line and rows[1] ~= rows[2] then
      local short = rows[1] < rows[2] and 1 or 2
      pad(bufs[short], s[short][i].line, math.abs(rows[1] - rows[2]), true)
      rows[short] = rows[3 - short]
    end
    rows[1], rows[2] = rows[1] + a.height, rows[2] + b.height
    last[1], last[2] = a.line or last[1], b.line or last[2]
  end
  if rows[1] ~= rows[2] then
    local short = rows[1] < rows[2] and 1 or 2
    if last[short] then
      pad(bufs[short], last[short], math.abs(rows[1] - rows[2]), false)
    end
  end
end

local function schedule_align(view)
  view.tick = (view.tick or 0) + 1
  local tick = view.tick
  vim.defer_fn(function()
    if view.tick == tick and not view.closing then
      M.align(view)
    end
  end, 50)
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

  local wrap = vim.wo[win].wrap
  vim.api.nvim_set_current_win(win)
  vim.cmd('leftabove vsplit')
  local base_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(base_win, buf)
  vim.cmd('diffthis')
  vim.api.nvim_set_current_win(win)
  vim.cmd('diffthis')
  vim.wo[win].wrap = vim.wo[win].wrap or wrap
  vim.wo[base_win].wrap = vim.wo[win].wrap

  local view = { win = win, base_win = base_win, buf = buf }
  view.group = vim.api.nvim_create_augroup('rediff_split_' .. buf, { clear = true })
  vim.api.nvim_create_autocmd('BufWipeout', {
    group = view.group,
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
  vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, {
    group = view.group,
    buffer = src,
    callback = function()
      schedule_align(view)
    end,
  })
  vim.api.nvim_create_autocmd({ 'WinResized', 'VimResized' }, {
    group = view.group,
    callback = function()
      schedule_align(view)
    end,
  })
  -- Keep wrapping the same in both panes.
  vim.api.nvim_create_autocmd('OptionSet', {
    group = view.group,
    pattern = { 'wrap', 'linebreak', 'number', 'relativenumber', 'signcolumn', 'foldcolumn', 'breakindent' },
    callback = function(a)
      local cur = vim.api.nvim_get_current_win()
      if a.match == 'wrap' and (cur == win or cur == base_win) then
        local other = cur == win and base_win or win
        if vim.api.nvim_win_is_valid(other) then
          vim.wo[other].wrap = vim.wo[cur].wrap
        end
      end
      schedule_align(view)
    end,
  })
  M.align(view)
  return view
end

function M.update(view, base)
  if vim.api.nvim_buf_is_valid(view.buf) then
    set_lines(view.buf, base)
    vim.fn.win_execute(view.win, 'diffupdate')
    M.align(view)
  end
end

function M.close(view)
  view.closing = true
  pcall(vim.api.nvim_del_augroup_by_id, view.group)
  if vim.api.nvim_win_is_valid(view.win) then
    vim.api.nvim_buf_clear_namespace(vim.api.nvim_win_get_buf(view.win), M.ns, 0, -1)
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
