local git = require('rediff.git')
local inline = require('rediff.inline')
local split = require('rediff.split')

local M = {}

M.config = {
  default_mode = 'inline', -- 'inline' | 'split'
  ref = 'HEAD',
  algorithm = 'histogram',
  debounce = 100,
  statusline = true, -- add the indicator to 'statusline' if it is unset
  signs = { add = '┃', change = '┃', delete = '▁', topdelete = '▔' },
  files = {
    width = 35,
    focus = true, -- move the cursor into the sidebar when it opens
    auto_diff = true, -- turn the diff on for files opened from the sidebar
  },
  keymaps = {
    toggle = '<leader>rd',
    inline = '<leader>ri',
    split = '<leader>rs',
    ref = '<leader>rr',
    files = '<leader>rf',
    next_hunk = ']h',
    prev_hunk = '[h',
  },
}

M.ref = M.config.ref
M.last_mode = M.config.default_mode

-- bufnr -> { mode, base, rows, view, group, timer }
local active = {}

local function notify(msg, level)
  vim.notify('rediff: ' .. msg, level or vim.log.levels.INFO)
end

-- Other plugins can follow rediff through these User autocmds:
--   RediffToggle  data = { buf, enabled, mode }
--   RediffRef     data = { ref }
local function emit(pattern, data)
  vim.api.nvim_exec_autocmds('User', { pattern = pattern, data = data, modeline = false })
  vim.cmd('redrawstatus!')
end

local function cur_buf()
  return vim.api.nvim_get_current_buf()
end

local function stop_timer(st)
  if st.timer then
    st.timer:stop()
    st.timer:close()
    st.timer = nil
  end
end

local function render(bufnr)
  local st = active[bufnr]
  if st and st.mode == 'inline' and vim.api.nvim_buf_is_loaded(bufnr) then
    st.rows = inline.render(bufnr, st.base, M.config)
  end
end

local function schedule_render(bufnr)
  local st = active[bufnr]
  stop_timer(st)
  st.timer = vim.loop.new_timer()
  st.timer:start(M.config.debounce, 0, vim.schedule_wrap(function()
    if active[bufnr] == st then
      stop_timer(st)
      render(bufnr)
    end
  end))
end

function M.is_enabled(bufnr)
  return active[(bufnr == nil or bufnr == 0) and cur_buf() or bufnr] ~= nil
end

-- '[rediff i HEAD]' (i/s = inline/split), '' when off.
function M.statusline(bufnr)
  if bufnr == nil or bufnr == 0 then
    local win = vim.g.statusline_winid
    bufnr = win and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) or cur_buf()
  end
  local st = active[bufnr]
  if not st then
    return ''
  end
  return ('[rediff %s %s]'):format(st.mode == 'split' and 's' or 'i', M.ref)
end

-- A window where the diff was turned on keeps it for every file opened in it
-- (w:rediff_follow = mode) until the user turns it off.
local function set_follow(bufnr, mode)
  for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
    vim.w[win].rediff_follow = mode
  end
end

-- opts.keep: internal teardown (buffer left the window, unloaded, re-enable);
-- the window keeps following.
function M.disable(bufnr, opts)
  bufnr = bufnr or cur_buf()
  if not (opts and opts.keep) then
    set_follow(bufnr, nil)
  end
  local st = active[bufnr]
  if not st then
    return
  end
  active[bufnr] = nil
  stop_timer(st)
  pcall(vim.api.nvim_del_augroup_by_id, st.group)
  if vim.api.nvim_buf_is_valid(bufnr) then
    inline.clear(bufnr)
  end
  if st.view then
    split.close(st.view)
  end
  emit('RediffToggle', { buf = bufnr, enabled = false })
end

-- opts.win: window to use for split mode. opts.silent: no warnings.
function M.enable(bufnr, mode, opts)
  bufnr = bufnr or cur_buf()
  mode = mode or M.last_mode
  opts = opts or {}
  local function warn(msg, level)
    if not opts.silent then
      notify(msg, level)
    end
  end
  local path = vim.api.nvim_buf_get_name(bufnr)
  if path == '' or vim.bo[bufnr].buftype ~= '' then
    return warn('not a file buffer', vim.log.levels.WARN)
  end
  local base, err = git.base_lines(path, M.ref)
  if not base then
    return warn(err, vim.log.levels.ERROR)
  end

  M.disable(bufnr, { keep = true })
  M.last_mode = mode
  local st = { mode = mode, base = base, rows = {} }
  active[bufnr] = st
  st.group = vim.api.nvim_create_augroup('rediff_buf_' .. bufnr, { clear = true })

  local function au(events, fn)
    vim.api.nvim_create_autocmd(events, { group = st.group, buffer = bufnr, callback = fn })
  end
  au({ 'BufWritePost', 'FocusGained' }, function()
    M.refresh(bufnr)
  end)
  au({ 'BufUnload', 'BufWipeout' }, function()
    M.disable(bufnr, { keep = true })
  end)

  if mode == 'inline' then
    au({ 'TextChanged', 'TextChangedI' }, function()
      schedule_render(bufnr)
    end)
    vim.api.nvim_create_autocmd('VimResized', {
      group = st.group,
      callback = function()
        render(bufnr)
      end,
    })
    render(bufnr)
  else
    local win = opts.win
      or (vim.api.nvim_get_current_buf() == bufnr and vim.api.nvim_get_current_win())
      or vim.fn.bufwinid(bufnr)
    if win == -1 then
      active[bufnr] = nil
      vim.api.nvim_del_augroup_by_id(st.group)
      return warn('buffer is not visible', vim.log.levels.WARN)
    end
    local name = ('rediff://%s/%s'):format(M.ref, git.relpath(path))
    st.view = split.open(win, base, name, function()
      if active[bufnr] == st then
        st.view = nil
        M.disable(bufnr)
      end
    end)
    au('BufWinLeave', function()
      M.disable(bufnr, { keep = true })
    end)
  end
  set_follow(bufnr, mode)
  emit('RediffToggle', { buf = bufnr, enabled = true, mode = mode })
end

function M.toggle(bufnr)
  bufnr = bufnr or cur_buf()
  if active[bufnr] then
    M.disable(bufnr)
  else
    M.enable(bufnr)
  end
end

-- Re-reads the base version from git (e.g. after a commit).
function M.refresh(bufnr)
  bufnr = bufnr or cur_buf()
  local st = active[bufnr]
  if not st then
    return
  end
  local base, err = git.base_lines(vim.api.nvim_buf_get_name(bufnr), M.ref)
  if not base then
    return notify(err, vim.log.levels.ERROR)
  end
  st.base = base
  if st.view then
    split.update(st.view, base)
  else
    render(bufnr)
  end
end

function M.get_ref()
  return M.ref
end

-- opts.silent: no message on success. Returns true when the ref was set.
function M.set_ref(ref, opts)
  local name = vim.api.nvim_buf_get_name(cur_buf())
  local dir = (name ~= '' and vim.bo.buftype == '') and vim.fn.fnamemodify(name, ':p:h') or vim.fn.getcwd()
  local ok, err = git.resolve(dir, ref)
  if not ok then
    notify(err, vim.log.levels.ERROR)
    return false
  end
  M.ref = ref
  for bufnr, st in pairs(active) do
    if st.view then
      -- The base pane is named after the ref, so rebuild it.
      M.enable(bufnr, 'split')
    else
      M.refresh(bufnr)
    end
  end
  emit('RediffRef', { ref = ref })
  if not (opts and opts.silent) then
    notify('diffing against ' .. ref)
  end
  return true
end

-- Sets the ref chosen by the user and shows the diff (inline) if it is off.
local function choose_ref(ref)
  local bufnr = cur_buf()
  if M.set_ref(ref) and not active[bufnr] and vim.bo[bufnr].buftype == ''
    and vim.api.nvim_buf_get_name(bufnr) ~= '' then
    M.enable(bufnr, 'inline')
  end
end

function M.pick_ref()
  local name = vim.api.nvim_buf_get_name(cur_buf())
  local dir = (name ~= '' and vim.bo.buftype == '') and vim.fn.fnamemodify(name, ':p:h') or vim.fn.getcwd()
  local items = {
    { label = 'Uncommitted changes (HEAD)', ref = 'HEAD' },
    { label = 'Unstaged changes (INDEX)', ref = 'INDEX' },
  }
  local def = git.default_branch(dir)
  if def then
    items[#items + 1] = { label = 'Merge-base with ' .. def, ref = 'merge-base:' .. def }
  end
  for _, b in ipairs(git.branches(dir)) do
    items[#items + 1] = { label = 'Branch  ' .. b, branch = b }
  end
  for _, c in ipairs(git.commits(dir, 30)) do
    items[#items + 1] = { label = 'Commit  ' .. c.sha .. '  ' .. c.subject, ref = c.sha }
  end
  items[#items + 1] = { label = 'Other…', custom = true }

  vim.ui.select(items, {
    prompt = 'Diff against (now ' .. M.ref .. '):',
    format_item = function(it)
      return it.label
    end,
  }, function(it)
    if not it then
      return
    end
    if it.custom then
      vim.ui.input({ prompt = 'Ref (rev, INDEX, merge-base:<rev>): ' }, function(ref)
        if ref and ref ~= '' then
          choose_ref(vim.trim(ref))
        end
      end)
    elseif it.branch then
      vim.ui.select({ 'tip', 'merge-base' }, {
        prompt = it.branch .. ':',
        format_item = function(x)
          return x == 'tip' and ('Tip of ' .. it.branch) or ('Merge-base of HEAD and ' .. it.branch)
        end,
      }, function(choice)
        if choice then
          choose_ref(choice == 'tip' and it.branch or ('merge-base:' .. it.branch))
        end
      end)
    else
      choose_ref(it.ref)
    end
  end)
end

local function jump(dir)
  local bufnr = cur_buf()
  local st = active[bufnr]
  if not st then
    return notify('diff is off', vim.log.levels.WARN)
  end
  if st.view then
    vim.cmd('normal! ' .. vim.v.count1 .. (dir > 0 and ']c' or '[c'))
    return
  end
  render(bufnr)
  local row = vim.api.nvim_win_get_cursor(0)[1] - 1
  local rows = st.rows
  for _ = 1, vim.v.count1 do
    local target
    for i = dir > 0 and 1 or #rows, dir > 0 and #rows or 1, dir do
      if (dir > 0 and rows[i] > row) or (dir < 0 and rows[i] < row) then
        target = rows[i]
        break
      end
    end
    if not target then
      break
    end
    row = target
  end
  vim.cmd("normal! m'")
  vim.api.nvim_win_set_cursor(0, { row + 1, 0 })
end

function M.next_hunk()
  jump(1)
end

function M.prev_hunk()
  jump(-1)
end

-- Command -------------------------------------------------------------------

local subcommands = {
  toggle = function() M.toggle() end,
  inline = function() M.enable(nil, 'inline') end,
  split = function() M.enable(nil, 'split') end,
  off = function() M.disable() end,
  refresh = function() M.refresh() end,
  next = function() M.next_hunk() end,
  prev = function() M.prev_hunk() end,
  files = function(args)
    local files = require('rediff.files')
    local sub = args[1] or 'toggle'
    if not files[sub] or not vim.tbl_contains({ 'toggle', 'open', 'close', 'refresh' }, sub) then
      return notify('usage: :Rediff files [toggle|open|close|refresh]', vim.log.levels.ERROR)
    end
    files[sub]()
  end,
  ref = function(args)
    if args[1] then
      choose_ref(args[1])
    else
      M.pick_ref()
    end
  end,
}

function M.command(o)
  local args = vim.deepcopy(o.fargs)
  local sub = table.remove(args, 1) or 'toggle'
  local fn = subcommands[sub]
  if not fn then
    return notify('unknown subcommand: ' .. sub, vim.log.levels.ERROR)
  end
  fn(args, o)
end

function M.complete(arglead, cmdline)
  local words = vim.split(cmdline, '%s+', { trimempty = false })
  if #words <= 2 then
    local names = vim.tbl_keys(subcommands)
    table.sort(names)
    return vim.tbl_filter(function(n)
      return vim.startswith(n, arglead)
    end, names)
  end
  if words[2] == 'files' and #words == 3 then
    return vim.tbl_filter(function(n)
      return vim.startswith(n, arglead)
    end, { 'close', 'open', 'refresh', 'toggle' })
  end
  if words[2] == 'ref' and #words == 3 then
    local refs = { 'HEAD', 'INDEX' }
    for _, b in ipairs(git.branches(vim.fn.getcwd())) do
      refs[#refs + 1] = b
      refs[#refs + 1] = 'merge-base:' .. b
    end
    return vim.tbl_filter(function(n)
      return vim.startswith(n, arglead)
    end, refs)
  end
  return {}
end

-- Setup ---------------------------------------------------------------------

local function highlights()
  local function link(name, to)
    vim.api.nvim_set_hl(0, name, { link = to, default = true })
  end
  local function pick(...)
    for _, g in ipairs({ ... }) do
      if vim.fn.hlexists(g) == 1 then
        return g
      end
    end
  end
  link('RediffAdd', 'DiffAdd')
  link('RediffChange', 'DiffChange')
  link('RediffDelete', 'DiffDelete')
  link('RediffAddSign', pick('Added', 'DiffAdd'))
  link('RediffChangeSign', pick('Changed', 'DiffChange'))
  link('RediffDeleteSign', pick('Removed', 'DiffDelete'))
  link('RediffFilesAdded', 'RediffAddSign')
  link('RediffFilesModified', 'RediffChangeSign')
  link('RediffFilesDeleted', 'RediffDeleteSign')
  link('RediffFilesDir', 'Directory')
  link('RediffFilesFold', 'NonText')
  link('RediffFilesHeader', 'Title')
  link('RediffFilesHint', 'Comment')
end

local function keymaps(km)
  if not km then
    return
  end
  local function map(modes, lhs, rhs, desc)
    if lhs then
      vim.keymap.set(modes, lhs, rhs, { desc = 'rediff: ' .. desc, silent = true })
    end
  end
  map('n', km.toggle, M.toggle, 'toggle diff')
  map('n', km.inline, function() M.enable(nil, 'inline') end, 'inline diff')
  map('n', km.split, function() M.enable(nil, 'split') end, 'split diff')
  map('n', km.ref, M.pick_ref, 'pick ref')
  map('n', km.next_hunk, M.next_hunk, 'next hunk')
  map('n', km.prev_hunk, M.prev_hunk, 'previous hunk')
  map('n', km.files, function() require('rediff.files').toggle() end, 'changed files')
end

local initialized = false

function M.init()
  if initialized then
    return
  end
  initialized = true
  highlights()
  local group = vim.api.nvim_create_augroup('rediff', { clear = true })
  vim.api.nvim_create_autocmd('ColorScheme', { group = group, callback = highlights })
  -- Carry the diff over to the next file opened in a following window.
  vim.api.nvim_create_autocmd('BufWinEnter', {
    group = group,
    callback = function(a)
      local win = vim.api.nvim_get_current_win()
      if not vim.w[win].rediff_follow then
        return
      end
      vim.schedule(function()
        local buf = a.buf
        if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= buf
          or active[buf] or vim.bo[buf].buftype ~= '' or vim.api.nvim_buf_get_name(buf) == '' then
          return
        end
        local mode = vim.w[win].rediff_follow
        if mode then
          M.enable(buf, mode, { win = win, silent = true })
        end
      end)
    end,
  })
end

function M.setup(opts)
  opts = opts or {}
  if opts.keymaps == false then
    M.config.keymaps = false
    opts.keymaps = nil
  end
  M.config = vim.tbl_deep_extend('force', M.config, opts)
  M.ref = M.config.ref
  M.last_mode = M.config.default_mode
  M.init()
  keymaps(M.config.keymaps)
  -- Default statusline plus indicator; merges with xamine's.
  if M.config.statusline then
    local function sl(parts)
      return '%<%f %h%w%m%r%=' .. parts .. '%-14.(%l,%c%V%) %P'
    end
    local own = "%(%{v:lua.require'rediff'.statusline()} %)"
    local xamine = "%(%{v:lua.require'xamine'.statusline()} %)"
    if vim.o.statusline == '' then
      vim.o.statusline = sl(own)
    elseif vim.o.statusline == sl(xamine) then
      vim.o.statusline = sl(xamine .. own)
    end
  end
end

return M
