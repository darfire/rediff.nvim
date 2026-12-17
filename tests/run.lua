-- Headless tests. Run with:
--   nvim --headless -u NONE -l tests/run.lua        (0.10+)
--   nvim --headless -u NONE -c 'luafile tests/run.lua'
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root)
vim.cmd('runtime plugin/rediff.lua')

local rediff = require('rediff')
local inline = require('rediff.inline')
rediff.setup({ debounce = 1 })
vim.notify = function(msg, level)
  if level and level >= vim.log.levels.ERROR then
    error(msg)
  end
end

local failures, passed = 0, 0
local function test(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
    print('ok   ' .. name)
  else
    failures = failures + 1
    print('FAIL ' .. name .. '\n     ' .. tostring(err))
  end
end

local function eq(a, b, msg)
  if not vim.deep_equal(a, b) then
    error(('%s: expected %s, got %s'):format(msg or 'eq', vim.inspect(b), vim.inspect(a)), 2)
  end
end

local function sh(dir, cmd)
  local out = vim.fn.system('cd ' .. vim.fn.shellescape(dir) .. ' && ' .. cmd)
  assert(vim.v.shell_error == 0, cmd .. ': ' .. out)
  return out
end

-- Fixture repo: main has a.txt v1, branch "feature" commits v2, worktree has v3.
local repo = vim.fn.tempname()
vim.fn.mkdir(repo, 'p')
sh(repo, 'git init -q -b main && git config user.email t@t && git config user.name t')
vim.fn.writefile({ 'one', 'two', 'three', 'four', 'five' }, repo .. '/a.txt')
sh(repo, 'git add . && git commit -qm v1 && git checkout -qb feature')
vim.fn.writefile({ 'one', 'TWO', 'three', 'four', 'five', 'six' }, repo .. '/a.txt')
sh(repo, 'git commit -qam v2')
vim.fn.writefile({ 'zero', 'one', 'TWO', 'three', 'five', 'six' }, repo .. '/a.txt')
vim.cmd('cd ' .. repo)
vim.cmd('edit a.txt')
local buf = vim.api.nvim_get_current_buf()

local function marks()
  return vim.api.nvim_buf_get_extmarks(buf, inline.ns, 0, -1, { details = true })
end

local function virt_rows()
  local out = {}
  for _, m in ipairs(marks()) do
    if m[4].virt_lines then
      local texts = vim.tbl_map(function(l)
        return vim.trim(l[1][1])
      end, m[4].virt_lines)
      out[#out + 1] = { row = m[2], above = m[4].virt_lines_above or false, lines = texts }
    end
  end
  return out
end

local function line_hls()
  local out = {}
  for _, m in ipairs(marks()) do
    if m[4].line_hl_group then
      out[m[2]] = m[4].line_hl_group
    end
  end
  return out
end

test('inline vs HEAD: deletion is virtual, additions highlighted', function()
  vim.cmd('Rediff inline')
  assert(rediff.is_enabled(buf))
  eq(line_hls(), { [0] = 'RediffAdd' })
  eq(virt_rows(), { { row = 3, above = false, lines = { 'four' } } })
end)

test('buffer stays editable and rerenders', function()
  assert(vim.bo[buf].modifiable)
  vim.api.nvim_buf_set_lines(buf, 0, 1, false, {})
  vim.cmd('doautocmd TextChanged')
  vim.wait(200, function()
    return line_hls()[0] == nil
  end)
  eq(line_hls(), {})
  vim.api.nvim_buf_set_lines(buf, 0, 0, false, { 'zero' })
  vim.cmd('doautocmd TextChanged')
  vim.wait(200, function()
    return line_hls()[0] ~= nil
  end)
  eq(line_hls(), { [0] = 'RediffAdd' })
end)

test('ref merge-base:main shows change as delete+add', function()
  vim.cmd('Rediff ref merge-base:main')
  local hls = line_hls()
  eq(hls[0], 'RediffAdd')
  eq(hls[2], 'RediffChange')
  eq(hls[5], 'RediffAdd')
  local v = virt_rows()
  eq(v[1], { row = 2, above = true, lines = { 'two' } })
  eq(v[2], { row = 3, above = false, lines = { 'four' } })
end)

test('hunk navigation skips to real lines', function()
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  rediff.next_hunk()
  eq(vim.api.nvim_win_get_cursor(0)[1], 3)
  rediff.next_hunk()
  eq(vim.api.nvim_win_get_cursor(0)[1], 4)
  rediff.next_hunk()
  eq(vim.api.nvim_win_get_cursor(0)[1], 6)
  rediff.prev_hunk()
  eq(vim.api.nvim_win_get_cursor(0)[1], 4)
end)

test('statusline shows mode and ref', function()
  eq(rediff.statusline(buf), '[rediff i merge-base:main]')
  local win = vim.api.nvim_get_current_win()
  eq(vim.api.nvim_eval_statusline(vim.o.statusline, { winid = win }).str:match('%[rediff[^]]*%]'),
    '[rediff i merge-base:main]')
end)

test('INDEX ref and toggle off clears everything', function()
  vim.cmd('Rediff ref INDEX')
  eq(line_hls()[2], nil)
  vim.cmd('Rediff')
  assert(not rediff.is_enabled(buf))
  eq(rediff.statusline(buf), '')
  eq(#marks(), 0)
  vim.cmd('Rediff ref HEAD')
end)

test('split mode: base pane, diff on, cursor stays in file', function()
  local win = vim.api.nvim_get_current_win()
  vim.cmd('Rediff split')
  eq(#vim.api.nvim_list_wins(), 2)
  eq(vim.api.nvim_get_current_win(), win)
  eq(rediff.statusline(), '[rediff s HEAD]')
  assert(vim.wo[win].diff)
  local other = vim.tbl_filter(function(w)
    return w ~= win
  end, vim.api.nvim_list_wins())[1]
  local base_buf = vim.api.nvim_win_get_buf(other)
  assert(not vim.bo[base_buf].modifiable)
  assert(vim.bo[buf].modifiable)
  eq(vim.api.nvim_buf_get_lines(base_buf, 0, -1, false), { 'one', 'TWO', 'three', 'four', 'five', 'six' })
  vim.cmd('Rediff split')
  eq(#vim.api.nvim_list_wins(), 2)
  vim.cmd('Rediff off')
  eq(#vim.api.nvim_list_wins(), 1)
  assert(not vim.wo[win].diff)
end)

test('split mode: closing base pane turns diff off', function()
  local win = vim.api.nvim_get_current_win()
  vim.cmd('Rediff split')
  vim.cmd('wincmd h')
  vim.cmd('close')
  vim.wait(100)
  assert(not rediff.is_enabled(buf))
  assert(not vim.wo[win].diff)
end)

test('split mode: wrapped lines stay aligned on screen', function()
  local long = ('word '):rep(40)
  vim.fn.writefile({ 'top', 'old ' .. long, 'common1', 'common2', 'tail' }, repo .. '/w.txt')
  sh(repo, 'git add w.txt && git commit -qm w')
  vim.fn.writefile({ 'top', 'new short', 'common1', 'added ' .. long, 'common2', 'tail' }, repo .. '/w.txt')
  vim.cmd('edit w.txt')
  local win = vim.api.nvim_get_current_win()
  vim.wo[win].wrap = true
  vim.cmd('Rediff split')
  local base_win = vim.fn.win_getid(vim.fn.winnr('h'))
  assert(vim.wo[base_win].wrap, 'base pane should follow wrap')
  local function row(w, l)
    vim.cmd('redraw')
    return vim.fn.screenpos(w, l, 1).row
  end
  -- base: top=1 old=2 common1=3 common2=4 tail=5; file: common1=3 common2=5 tail=6
  assert(row(base_win, 2) > 0)
  eq(row(win, 3), row(base_win, 3), 'common1')
  eq(row(win, 5), row(base_win, 4), 'common2')
  eq(row(win, 6), row(base_win, 5), 'tail')

  -- Edits re-align.
  vim.api.nvim_buf_set_lines(0, 1, 2, false, { 'new ' .. long .. long })
  vim.cmd('doautocmd TextChanged')
  vim.wait(300, function()
    return row(win, 3) == row(base_win, 3)
  end)
  eq(row(win, 3), row(base_win, 3), 'common1 after edit')
  eq(row(win, 6), row(base_win, 5), 'tail after edit')

  -- Turning wrap off removes padding in both panes.
  vim.wo[win].wrap = false
  vim.wait(300, function()
    return not vim.wo[base_win].wrap
  end)
  vim.wait(200)
  eq(#vim.api.nvim_buf_get_extmarks(0, require('rediff.split').ns, 0, -1, {}), 0)
  vim.cmd('Rediff off')
  vim.cmd('silent! checkout -- w.txt')
  vim.cmd('bwipe!')
  vim.cmd('buffer ' .. buf)
end)

test('untracked file diffs as all-added', function()
  vim.fn.writefile({ 'x', 'y' }, repo .. '/new.txt')
  vim.cmd('edit new.txt')
  vim.cmd('Rediff inline')
  local hls = {}
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, inline.ns, 0, -1, { details = true })) do
    hls[m[2]] = m[4].line_hl_group
  end
  eq(hls, { [0] = 'RediffAdd', [1] = 'RediffAdd' })
  vim.cmd('Rediff off')
  vim.cmd('bwipe!')
  vim.cmd('buffer ' .. buf)
end)

test(':Rediff ref turns the diff on inline; set_ref does not', function()
  assert(not rediff.is_enabled(buf))
  rediff.set_ref('main', { silent = true })
  assert(not rediff.is_enabled(buf))
  vim.cmd('Rediff ref HEAD')
  assert(rediff.is_enabled(buf))
  eq(line_hls()[0], 'RediffAdd')
  vim.cmd('Rediff split')
  vim.cmd('Rediff ref HEAD')
  eq(#vim.api.nvim_list_wins(), 2)
  vim.cmd('Rediff off')
end)

test('api: get_ref/set_ref and User events', function()
  local seen = {}
  local id = vim.api.nvim_create_autocmd('User', {
    pattern = { 'RediffRef', 'RediffToggle' },
    callback = function(a)
      seen[#seen + 1] = { a.match, a.data.ref or a.data.enabled }
    end,
  })
  eq(rediff.get_ref(), 'HEAD')
  local notify = vim.notify
  vim.notify = function() end
  eq(rediff.set_ref('nope', { silent = true }), false)
  vim.notify = notify
  eq(rediff.set_ref('main', { silent = true }), true)
  eq(rediff.get_ref(), 'main')
  rediff.enable(buf, 'inline')
  rediff.disable(buf)
  rediff.set_ref('HEAD', { silent = true })
  vim.api.nvim_del_autocmd(id)
  eq(seen, { { 'RediffRef', 'main' }, { 'RediffToggle', true }, { 'RediffToggle', false }, { 'RediffRef', 'HEAD' } })
end)

test('diff follows to the next file in the window until turned off', function()
  vim.fn.writefile({ 'b1' }, repo .. '/b.txt')
  sh(repo, 'git add b.txt && git commit -qm b')
  vim.fn.writefile({ 'b1', 'b2' }, repo .. '/b.txt')
  vim.cmd('Rediff inline')
  vim.cmd('edit b.txt')
  local b = vim.api.nvim_get_current_buf()
  vim.wait(200, function()
    return rediff.is_enabled(b)
  end)
  assert(rediff.is_enabled(b), 'inline follows')
  vim.cmd('Rediff off')
  vim.cmd('buffer ' .. buf)
  vim.wait(50)
  assert(rediff.is_enabled(buf), 'first buffer keeps its diff')
  vim.cmd('Rediff off')
  vim.cmd('buffer ' .. b)
  vim.wait(50)
  assert(not rediff.is_enabled(b), 'off stops following')

  -- Split: base pane is rebuilt for the new file.
  vim.cmd('buffer ' .. buf)
  local win = vim.api.nvim_get_current_win()
  vim.cmd('Rediff split')
  vim.cmd('buffer ' .. b)
  vim.wait(200, function()
    return rediff.is_enabled(b)
  end)
  assert(rediff.is_enabled(b), 'split follows')
  assert(not rediff.is_enabled(buf))
  eq(#vim.api.nvim_list_wins(), 2)
  eq(vim.api.nvim_get_current_win(), win)
  local base_buf = vim.api.nvim_win_get_buf(vim.fn.win_getid(vim.fn.winnr('h')))
  eq(vim.api.nvim_buf_get_lines(base_buf, 0, -1, false), { 'b1' })
  vim.cmd('Rediff off')
  eq(#vim.api.nvim_list_wins(), 1)
  vim.cmd('buffer ' .. buf)
  vim.wait(50)
  assert(not rediff.is_enabled(buf))
end)

test('files sidebar: tree, hints, fold, open, toggle', function()
  vim.cmd('silent! only')
  local files = require('rediff.files')
  local r2 = vim.fn.tempname()
  vim.fn.mkdir(r2 .. '/a/b/c', 'p')
  sh(r2, 'git init -q -b main && git config user.email t@t && git config user.name t')
  vim.fn.writefile({ '1', '2', '3' }, r2 .. '/a/b/c/x.txt')
  vim.fn.writefile({ 'old', 'file', 'content', 'here' }, r2 .. '/gone.txt')
  vim.fn.writefile({ 'r1', 'r2', 'r3', 'r4', 'r5' }, r2 .. '/ren.txt')
  sh(r2, 'git add . && git commit -qm v1')
  vim.fn.writefile({ '1', 'TWO', '3', '4' }, r2 .. '/a/b/c/x.txt')
  sh(r2, 'rm gone.txt && git mv ren.txt moved.txt')
  vim.fn.writefile({ 'new' }, r2 .. '/untracked.txt')
  vim.cmd('cd ' .. r2)
  vim.cmd('edit ' .. r2 .. '/moved.txt')
  rediff.set_ref('HEAD', { silent = true })
  rediff.last_mode = 'inline'
  local file_win = vim.api.nvim_get_current_win()

  vim.cmd('Rediff files')
  assert(files.is_open(), 'sidebar open')
  local sb = files._state.buf
  local sw = vim.api.nvim_get_current_win()
  eq(vim.api.nvim_win_get_buf(sw), sb, 'focus in sidebar')
  eq(vim.api.nvim_buf_get_lines(sb, 0, -1, false), {
    ' HEAD  4 files  +3 -5',
    '▾ a/b/c/',
    '    M x.txt +2 -1',
    '  D gone.txt -4',
    '  R moved.txt ← ren.txt',
    '  ? untracked.txt +1',
  })
  eq(vim.api.nvim_win_get_cursor(sw)[1], 5, 'cursor starts on current file')

  -- Fold the dir (from the file inside it), then unfold.
  vim.api.nvim_win_set_cursor(sw, { 3, 0 })
  vim.cmd('normal za')
  eq(vim.api.nvim_buf_get_lines(sb, 1, 3, false), { '▸ a/b/c/', '  D gone.txt -4' })
  vim.cmd('normal zR')
  eq(vim.api.nvim_buf_line_count(sb), 6)

  -- Open a file: lands in the file window with the diff on.
  vim.api.nvim_win_set_cursor(sw, { 3, 0 })
  vim.cmd('normal \r')
  eq(vim.api.nvim_get_current_win(), file_win, 'opened in the file window')
  eq(vim.fn.expand('%:t'), 'x.txt')
  assert(rediff.is_enabled(0), 'diff turned on')

  -- Deleted file opens read-only with its old content.
  vim.api.nvim_set_current_win(sw)
  vim.api.nvim_win_set_cursor(sw, { 4, 0 })
  vim.cmd('normal \r')
  eq(vim.api.nvim_buf_get_lines(0, 0, -1, false), { 'old', 'file', 'content', 'here' })
  eq(vim.bo.modifiable, false)

  -- Ref change refreshes the list.
  rediff.set_ref('INDEX', { silent = true })
  eq(vim.api.nvim_buf_get_lines(sb, 0, 1, false)[1]:match('^ INDEX'), ' INDEX')

  vim.cmd('Rediff files')
  assert(not files.is_open(), 'toggled closed')
  rediff.disable(vim.fn.bufnr(r2 .. '/a/b/c/x.txt'))
  vim.fn.delete(r2, 'rf')
end)

print(('\n%d passed, %d failed'):format(passed, failures))
vim.fn.delete(repo, 'rf')
vim.cmd(failures > 0 and 'cquit 1' or 'qall!')
