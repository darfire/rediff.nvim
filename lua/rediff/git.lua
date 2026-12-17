-- Thin wrappers around the git CLI.
local M = {}

local function run(cwd, args)
  local cmd = { 'git', '-C', cwd }
  vim.list_extend(cmd, args)
  local out = vim.fn.systemlist(cmd)
  return out, vim.v.shell_error
end

local function split_path(path)
  return vim.fn.fnamemodify(path, ':p:h'), vim.fn.fnamemodify(path, ':t')
end

function M.root(path)
  local dir = vim.fn.isdirectory(path) == 1 and path or split_path(path)
  local out, code = run(dir, { 'rev-parse', '--show-toplevel' })
  if code ~= 0 then
    return nil
  end
  return out[1]
end

-- Path of `path` relative to the repository root.
function M.relpath(path)
  local dir, name = split_path(path)
  local out, code = run(dir, { 'ls-files', '--full-name', '--error-unmatch', '--', name })
  if code == 0 and out[1] then
    return out[1]
  end
  -- Untracked: derive it from the top-level path.
  local root = M.root(path)
  local abs = vim.fn.resolve(vim.fn.fnamemodify(path, ':p'))
  root = root and vim.fn.resolve(root)
  if root and abs:sub(1, #root + 1) == root .. '/' then
    return abs:sub(#root + 2)
  end
  return name
end

-- Ref spec strings:
--   HEAD               working tree vs last commit (all uncommitted changes)
--   INDEX              working tree vs index (unstaged changes)
--   merge-base:<rev>   working tree vs merge-base(HEAD, <rev>)
--   <rev>              working tree vs any commit / branch / tag
function M.resolve(dir, ref)
  if ref == 'INDEX' then
    return ':0'
  end
  local mb = ref:match('^merge%-base:(.+)$')
  if mb then
    local out, code = run(dir, { 'merge-base', 'HEAD', mb })
    if code ~= 0 or not out[1] then
      return nil, ('no merge-base between HEAD and %s'):format(mb)
    end
    return out[1]
  end
  local out, code = run(dir, { 'rev-parse', '--verify', '--quiet', ref .. '^{commit}' })
  if code ~= 0 or not out[1] then
    return nil, ('unknown ref: %s'):format(ref)
  end
  return out[1]
end

-- Returns the content of `path` at `ref` as a list of lines.
-- A file missing at that ref yields an empty list (it is all new).
function M.base_lines(path, ref)
  local dir, name = split_path(path)
  if not M.root(path) then
    return nil, 'not inside a git repository'
  end
  local rev, err = M.resolve(dir, ref)
  if not rev then
    return nil, err
  end
  local out, code = run(dir, { 'show', rev .. ':./' .. name })
  if code ~= 0 then
    return {}
  end
  return out
end

function M.branches(dir)
  local out, code = run(dir, { 'for-each-ref', '--format=%(refname:short)', 'refs/heads', 'refs/remotes' })
  if code ~= 0 then
    return {}
  end
  return vim.tbl_filter(function(b)
    return not b:match('/HEAD$') and b ~= 'origin'
  end, out)
end

function M.commits(dir, n)
  local out, code = run(dir, { 'log', '--format=%h%x09%s', '-n', tostring(n or 30) })
  if code ~= 0 then
    return {}
  end
  return vim.tbl_map(function(l)
    local sha, subject = l:match('^(%S+)\t(.*)$')
    return { sha = sha, subject = subject }
  end, out)
end

-- Best guess at the branch a review should be based on.
function M.default_branch(dir)
  local out, code = run(dir, { 'symbolic-ref', '--quiet', '--short', 'refs/remotes/origin/HEAD' })
  if code == 0 and out[1] then
    return out[1]
  end
  for _, b in ipairs({ 'main', 'master', 'origin/main', 'origin/master' }) do
    local _, c = run(dir, { 'rev-parse', '--verify', '--quiet', b })
    if c == 0 then
      return b
    end
  end
end

-- Raw stdout (keeps NUL bytes, unlike systemlist).
local function run_raw(cwd, args)
  local cmd = { 'git', '-C', cwd }
  vim.list_extend(cmd, args)
  local r = vim.system(cmd):wait()
  return r.stdout or '', r.code
end

local function nul_split(s)
  local out = {}
  for tok in s:gmatch('([^%z]*)%z') do
    out[#out + 1] = tok
  end
  return out
end

-- Line count of an untracked file (nil if too big), and whether it is binary.
local function count_lines(path)
  local st = vim.uv.fs_stat(path)
  if not st or st.type ~= 'file' or st.size > 2 * 1024 * 1024 then
    return nil
  end
  local fd = io.open(path, 'rb')
  if not fd then
    return nil
  end
  local data = fd:read('*a') or ''
  fd:close()
  if data:find('%z') then
    return nil, true
  end
  local _, n = data:gsub('\n', '')
  if #data > 0 and data:sub(-1) ~= '\n' then
    n = n + 1
  end
  return n
end

-- Files changed in the working tree against `ref` (see M.resolve), relative
-- to the repo root. Returns files, err, root. Each file:
--   { path, status, old, added, removed, binary }
-- status: A added, M modified, D deleted, R renamed, T type change, ? untracked.
function M.changed_files(dir, ref)
  local root = M.root(dir)
  if not root then
    return nil, 'not inside a git repository'
  end
  local revargs = {}
  if ref ~= 'INDEX' then
    local rev, err = M.resolve(root, ref)
    if not rev then
      return nil, err
    end
    revargs = { rev }
  end
  local function diff(kind)
    local args = { 'diff', kind, '-z', '-M' }
    vim.list_extend(args, revargs)
    args[#args + 1] = '--'
    local out, code = run_raw(root, args)
    return code == 0 and nul_split(out) or nil
  end

  local ns = diff('--name-status')
  if not ns then
    return nil, 'git diff failed'
  end
  local by_path, files = {}, {}
  local i = 1
  while i <= #ns do
    local status = ns[i]:sub(1, 1)
    local f
    if status == 'R' or status == 'C' then
      f = { status = status, old = ns[i + 1], path = ns[i + 2] }
      i = i + 3
    else
      f = { status = status, path = ns[i + 1] }
      i = i + 2
    end
    if f.path and f.path ~= '' then
      files[#files + 1] = f
      by_path[f.path] = f
    end
  end

  local num = diff('--numstat') or {}
  i = 1
  while i <= #num do
    local a, d, path = num[i]:match('^(%S+)\t(%S+)\t(.*)$')
    i = i + 1
    if a and path == '' then -- rename: old and new paths follow
      path = num[i + 1]
      i = i + 2
    end
    local f = path and by_path[path]
    if f then
      if a == '-' then
        f.binary = true
      else
        f.added, f.removed = tonumber(a), tonumber(d)
      end
    end
  end

  local out = run_raw(root, { 'ls-files', '--others', '--exclude-standard', '-z' })
  for _, path in ipairs(nul_split(out)) do
    if path ~= '' and not by_path[path] then
      local n, bin = count_lines(root .. '/' .. path)
      files[#files + 1] = { status = '?', path = path, added = n, removed = n and 0, binary = bin }
    end
  end

  table.sort(files, function(x, y)
    return x.path < y.path
  end)
  return files, nil, root
end

-- Content of repo-relative `relpath` at `ref`, as lines.
function M.show(root, ref, relpath)
  local rev, err = M.resolve(root, ref)
  if not rev then
    return nil, err
  end
  local out, code = run(root, { 'show', rev .. ':' .. relpath })
  if code ~= 0 then
    return nil, ('%s not found at %s'):format(relpath, ref)
  end
  return out
end

return M
