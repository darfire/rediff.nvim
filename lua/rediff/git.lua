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

return M
