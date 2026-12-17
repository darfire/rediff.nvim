-- Sidebar listing the files changed against the current ref, as a tree.
-- Directories with a single subdirectory are compacted (a/b/c/), and any
-- directory can be folded. <CR> opens the file in the last used window.
local git = require('rediff.git')

local M = {}

M.ns = vim.api.nvim_create_namespace('rediff_files')

local S = {
  buf = nil, -- sidebar buffer (kept hidden while closed)
  root = nil, -- repo root
  files = {},
  items = {}, -- row (1-based) -> { kind = 'header'|'dir'|'file', path, file }
  collapsed = {}, -- dir path -> true
  last_win = nil, -- last normal window, where files are opened
  group = nil,
}

local function rediff()
  return require('rediff')
end

local function cfg()
  return rediff().config.files
end

local function notify(msg, level)
  vim.notify('rediff: ' .. msg, level or vim.log.levels.INFO)
end

local function find_win()
  if not (S.buf and vim.api.nvim_buf_is_valid(S.buf)) then
    return nil
  end
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_buf(w) == S.buf then
      return w
    end
  end
end

function M.is_open()
  return find_win() ~= nil
end

-- Tree ------------------------------------------------------------------------

local function new_dir(name, path)
  return { name = name, path = path, dirs = {}, files = {} }
end

local function build(files)
  local top = new_dir('', '')
  for _, f in ipairs(files) do
    local parts = vim.split(f.path, '/', { plain = true })
    local node = top
    for i = 1, #parts - 1 do
      local p = parts[i]
      if not node.dirs[p] then
        node.dirs[p] = new_dir(p, node.path == '' and p or (node.path .. '/' .. p))
      end
      node = node.dirs[p]
    end
    f.name = parts[#parts]
    table.insert(node.files, f)
  end
  -- Merge chains of directories that only hold one directory.
  local function compact(node)
    for key, d in pairs(node.dirs) do
      while #d.files == 0 and vim.tbl_count(d.dirs) == 1 do
        local _, sub = next(d.dirs)
        d = { name = d.name .. '/' .. sub.name, path = sub.path, dirs = sub.dirs, files = sub.files }
      end
      node.dirs[key] = d
      compact(d)
    end
  end
  compact(top)
  return top
end

local function sorted_dirs(node)
  local list = vim.tbl_values(node.dirs)
  table.sort(list, function(a, b)
    return a.name < b.name
  end)
  return list
end

local status_hl = {
  A = 'RediffFilesAdded',
  ['?'] = 'RediffFilesAdded',
  D = 'RediffFilesDeleted',
}

-- Short hint after the name: "+12 -3", "bin", "← old/name".
local function hint(f)
  local parts = {}
  if f.binary then
    parts[#parts + 1] = { 'bin', 'RediffFilesHint' }
  else
    if f.added and f.added > 0 then
      parts[#parts + 1] = { '+' .. f.added, 'RediffFilesAdded' }
    end
    if f.removed and f.removed > 0 then
      parts[#parts + 1] = { '-' .. f.removed, 'RediffFilesDeleted' }
    end
  end
  if f.old then
    parts[#parts + 1] = { '← ' .. f.old, 'RediffFilesHint' }
  end
  return parts
end

-- Rendering -------------------------------------------------------------------

local function item_at(row)
  return S.items[row]
end

local function row_of(path)
  for row, it in pairs(S.items) do
    if it.path == path then
      return row
    end
  end
end

local function render()
  if not (S.buf and vim.api.nvim_buf_is_valid(S.buf)) then
    return
  end
  local win = find_win()
  local keep = win and item_at(vim.api.nvim_win_get_cursor(win)[1])

  local lines, hls, items = {}, {}, {}
  local function add(chunks, item)
    local text, col = '', 0
    local row = #lines
    for _, c in ipairs(chunks) do
      if c[2] then
        hls[#hls + 1] = { row, col, col + #c[1], c[2] }
      end
      text = text .. c[1]
      col = col + #c[1]
    end
    lines[#lines + 1] = text
    items[#lines] = item
  end

  local plus, minus = 0, 0
  for _, f in ipairs(S.files) do
    plus, minus = plus + (f.added or 0), minus + (f.removed or 0)
  end
  add({
    { ' ' .. rediff().get_ref(), 'RediffFilesHeader' },
    { ('  %d file%s  '):format(#S.files, #S.files == 1 and '' or 's'), 'RediffFilesHint' },
    { '+' .. plus, 'RediffFilesAdded' },
    { ' ' },
    { '-' .. minus, 'RediffFilesDeleted' },
  }, { kind = 'header' })
  if #S.files == 0 then
    add({ { '  no changes', 'RediffFilesHint' } }, { kind = 'header' })
  end

  local function walk(node, depth)
    local indent = string.rep('  ', depth)
    for _, d in ipairs(sorted_dirs(node)) do
      local closed = S.collapsed[d.path]
      add({
        { indent .. (closed and '▸ ' or '▾ '), 'RediffFilesFold' },
        { d.name .. '/', 'RediffFilesDir' },
      }, { kind = 'dir', path = d.path, depth = depth })
      if not closed then
        walk(d, depth + 1)
      end
    end
    for _, f in ipairs(node.files) do
      local chunks = {
        { indent .. '  ' },
        { f.status, status_hl[f.status] or 'RediffFilesModified' },
        { ' ' .. f.name },
      }
      for _, h in ipairs(hint(f)) do
        chunks[#chunks + 1] = { ' ' }
        chunks[#chunks + 1] = h
      end
      add(chunks, { kind = 'file', path = f.path, file = f, depth = depth })
    end
  end
  walk(build(S.files), 0)

  S.items = items
  vim.bo[S.buf].modifiable = true
  vim.api.nvim_buf_set_lines(S.buf, 0, -1, false, lines)
  vim.bo[S.buf].modifiable = false
  vim.bo[S.buf].modified = false
  vim.api.nvim_buf_clear_namespace(S.buf, M.ns, 0, -1)
  for _, h in ipairs(hls) do
    vim.api.nvim_buf_set_extmark(S.buf, M.ns, h[1], h[2], { end_col = h[3], hl_group = h[4] })
  end

  if win then
    local row = keep and keep.path and row_of(keep.path)
    if row then
      vim.api.nvim_win_set_cursor(win, { row, 0 })
    end
  end
end

function M.refresh()
  if not S.root then
    return
  end
  local files, err = git.changed_files(S.root, rediff().get_ref())
  if not files then
    S.files = {}
    render()
    return notify(err, vim.log.levels.ERROR)
  end
  S.files = files
  render()
end

-- Opening files ---------------------------------------------------------------

local function usable(w)
  if not (w and vim.api.nvim_win_is_valid(w)) or w == find_win() then
    return false
  end
  if vim.api.nvim_win_get_tabpage(w) ~= vim.api.nvim_get_current_tabpage() then
    return false
  end
  if vim.fn.win_gettype(w) ~= '' or vim.api.nvim_win_get_config(w).relative ~= '' then
    return false
  end
  local b = vim.api.nvim_win_get_buf(w)
  return vim.bo[b].buftype == '' or vim.b[b].rediff_deleted == true
end

local function target_win()
  if usable(S.last_win) then
    return S.last_win
  end
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if usable(w) then
      return w
    end
  end
  -- Only the sidebar (and maybe scratch panes) left: make a window for files.
  local sw = find_win()
  vim.cmd('botright vnew')
  local w = vim.api.nvim_get_current_win()
  if sw then
    vim.api.nvim_win_set_width(sw, cfg().width)
  end
  return w
end

-- A deleted file has no buffer to edit: show its old content, read-only.
local function show_deleted(win, f)
  local ref = rediff().get_ref()
  local lines, err = git.show(S.root, ref, f.path)
  if not lines then
    return notify(err, vim.log.levels.ERROR)
  end
  local name = ('rediff-deleted://%s/%s'):format(ref, f.path)
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(b) == name then
      vim.api.nvim_buf_delete(b, { force = true })
    end
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  pcall(vim.api.nvim_buf_set_name, buf, name)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  vim.b[buf].rediff_deleted = true
  local ft = vim.filetype.match({ filename = f.path })
  if ft then
    vim.bo[buf].filetype = ft
  end
  for i = 0, #lines - 1 do
    vim.api.nvim_buf_set_extmark(buf, M.ns, i, 0, { line_hl_group = 'RediffDelete' })
  end
  vim.api.nvim_win_set_buf(win, buf)
end

local function open_file(f, stay)
  local sw = find_win()
  local win = target_win()
  vim.api.nvim_set_current_win(win)
  if f.status == 'D' then
    show_deleted(win, f)
  else
    local ok, err = pcall(vim.cmd, 'edit ' .. vim.fn.fnameescape(S.root .. '/' .. f.path))
    if not ok then
      return notify(tostring(err), vim.log.levels.ERROR)
    end
    -- Show the diff, unless the window already carries it to new files.
    local r = rediff()
    local buf = vim.api.nvim_get_current_buf()
    if cfg().auto_diff and not vim.w[win].rediff_follow and not r.is_enabled(buf) then
      r.enable(buf, r.last_mode, { win = win, silent = true })
    end
  end
  S.last_win = win
  if stay and sw and vim.api.nvim_win_is_valid(sw) then
    vim.api.nvim_set_current_win(sw)
  end
end

-- Sidebar actions -------------------------------------------------------------

local function cursor_item()
  local w = find_win()
  return w and item_at(vim.api.nvim_win_get_cursor(w)[1])
end

local function toggle_dir(path, state)
  if state == nil then
    state = not S.collapsed[path]
  end
  S.collapsed[path] = state or nil
  render()
  local w, row = find_win(), row_of(path)
  if w and row then
    vim.api.nvim_win_set_cursor(w, { row, 0 })
  end
end

-- The dir holding a file row (to fold from inside it).
local function parent_dir(row)
  local depth = S.items[row] and S.items[row].depth or 0
  for r = row - 1, 1, -1 do
    local it = S.items[r]
    if it and it.kind == 'dir' and it.depth < depth then
      return it.path
    end
  end
end

local actions = {}

function actions.open(stay)
  local it = cursor_item()
  if not it then
    return
  end
  if it.kind == 'dir' then
    toggle_dir(it.path)
  elseif it.kind == 'file' then
    open_file(it.file, stay)
  end
end

function actions.fold(state)
  local it = cursor_item()
  if not it then
    return
  end
  if it.kind == 'dir' then
    toggle_dir(it.path, state)
  elseif it.kind == 'file' then
    local p = parent_dir(vim.api.nvim_win_get_cursor(find_win())[1])
    if p then
      toggle_dir(p, state == nil and true or state)
    end
  end
end

function actions.fold_all(state)
  if state then
    local function mark(node)
      for _, d in pairs(node.dirs) do
        S.collapsed[d.path] = true
        mark(d)
      end
    end
    mark(build(S.files))
  else
    S.collapsed = {}
  end
  render()
end

local help = {
  '<CR> o   open file / fold dir',
  'p        open, keep focus here',
  '<Tab> za fold / unfold dir',
  'zM zR    fold / unfold all',
  'R        refresh',
  'r        pick ref',
  'q        close',
  '',
  'A new  ? untracked  M modified',
  'D deleted  R renamed  T type',
}

local function set_keymaps(buf)
  local function map(lhs, fn, desc)
    vim.keymap.set('n', lhs, fn, { buffer = buf, nowait = true, silent = true, desc = 'rediff: ' .. desc })
  end
  map('<CR>', function() actions.open(false) end, 'open')
  map('o', function() actions.open(false) end, 'open')
  map('<2-LeftMouse>', function() actions.open(false) end, 'open')
  map('p', function() actions.open(true) end, 'preview')
  map('<Tab>', function() actions.fold() end, 'fold')
  map('za', function() actions.fold() end, 'fold')
  map('zc', function() actions.fold(true) end, 'fold')
  map('zo', function() actions.fold(false) end, 'unfold')
  map('zM', function() actions.fold_all(true) end, 'fold all')
  map('zR', function() actions.fold_all(false) end, 'unfold all')
  map('R', M.refresh, 'refresh')
  map('r', function() rediff().pick_ref() end, 'pick ref')
  map('q', M.close, 'close')
  map('g?', function()
    vim.notify(table.concat(help, '\n'), vim.log.levels.INFO, { title = 'rediff files' })
  end, 'help')
end

local function ensure_buf()
  if S.buf and vim.api.nvim_buf_is_valid(S.buf) then
    return S.buf
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'hide'
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false
  pcall(vim.api.nvim_buf_set_name, buf, 'rediff://files')
  vim.bo[buf].filetype = 'rediff-files'
  set_keymaps(buf)
  S.buf = buf
  return buf
end

-- Follow the editor: refresh on save/ref change, track the file in view.
local function setup_autocmds()
  if S.group then
    return
  end
  S.group = vim.api.nvim_create_augroup('rediff_files', { clear = true })
  local function au(events, opts)
    opts.group = S.group
    vim.api.nvim_create_autocmd(events, opts)
  end
  au('User', {
    pattern = 'RediffRef',
    callback = function()
      if M.is_open() then
        M.refresh()
      end
    end,
  })
  au({ 'BufWritePost', 'FocusGained', 'ShellCmdPost' }, {
    callback = function()
      if M.is_open() then
        M.refresh()
      end
    end,
  })
  au({ 'BufEnter', 'WinEnter' }, {
    callback = function()
      local win = vim.api.nvim_get_current_win()
      if win == find_win() or not usable(win) then
        return
      end
      S.last_win = win
      local sw = find_win()
      local name = vim.api.nvim_buf_get_name(0)
      if not (sw and S.root and name ~= '') then
        return
      end
      local abs = vim.fn.resolve(vim.fn.fnamemodify(name, ':p'))
      local root = vim.fn.resolve(S.root)
      if abs:sub(1, #root + 1) == root .. '/' then
        local row = row_of(abs:sub(#root + 2))
        if row then
          vim.api.nvim_win_set_cursor(sw, { row, 0 })
        end
      end
    end,
  })
  -- :q in the last real window should not leave the sidebar behind.
  au('QuitPre', {
    callback = function()
      local sw = find_win()
      local cur = vim.api.nvim_get_current_win()
      if not sw or cur == sw then
        return
      end
      for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if w ~= cur and w ~= sw and vim.api.nvim_win_get_config(w).relative == '' then
          return
        end
      end
      pcall(vim.api.nvim_win_close, sw, true)
    end,
  })
end

-- Open / close ----------------------------------------------------------------

function M.open()
  if M.is_open() then
    return vim.api.nvim_set_current_win(find_win())
  end
  local cur = vim.api.nvim_get_current_win()
  local name = vim.api.nvim_buf_get_name(0)
  local dir = (name ~= '' and vim.bo.buftype == '') and vim.fn.fnamemodify(name, ':p:h') or vim.fn.getcwd()
  local root = git.root(dir)
  if not root then
    return notify('not inside a git repository', vim.log.levels.WARN)
  end
  S.root = root
  setup_autocmds()
  local buf = ensure_buf()
  vim.cmd(('topleft %dvsplit'):format(cfg().width))
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(win, buf)
  local wo = vim.wo[win]
  wo.number, wo.relativenumber, wo.spell, wo.list = false, false, false, false
  wo.signcolumn, wo.foldcolumn, wo.statuscolumn = 'no', '0', ''
  wo.wrap, wo.cursorline, wo.winfixwidth = false, true, true
  -- The split copied these from the source window (e.g. a split diff).
  wo.diff, wo.scrollbind, wo.cursorbind, wo.foldenable = false, false, false, false
  if usable(cur) then
    S.last_win = cur
  end
  M.refresh()
  -- Start on the file being edited, or the first file.
  local cur_name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(cur))
  local root_r = vim.fn.resolve(root)
  local abs = cur_name ~= '' and vim.fn.resolve(vim.fn.fnamemodify(cur_name, ':p')) or ''
  local row = abs:sub(1, #root_r + 1) == root_r .. '/' and row_of(abs:sub(#root_r + 2))
  if not row then
    for r = 1, vim.api.nvim_buf_line_count(buf) do
      if S.items[r] and S.items[r].kind == 'file' then
        row = r
        break
      end
    end
  end
  if row then
    vim.api.nvim_win_set_cursor(win, { row, 0 })
  end
  if not cfg().focus and vim.api.nvim_win_is_valid(cur) then
    vim.api.nvim_set_current_win(cur)
  end
end

function M.close()
  local w = find_win()
  if not w then
    return
  end
  if #vim.api.nvim_tabpage_list_wins(0) == 1 then
    vim.cmd('enew')
  else
    vim.api.nvim_win_close(w, true)
  end
end

function M.toggle()
  if M.is_open() then
    M.close()
  else
    M.open()
  end
end

-- For tests.
M._state = S

return M
