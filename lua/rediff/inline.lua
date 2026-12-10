-- Single-pane (unified) diff drawn over the live buffer with extmarks.
-- Removed lines are virtual lines, so the cursor never lands on them and
-- every real line stays editable.
local M = {}

local diff = (vim.text and vim.text.diff) or vim.diff

M.ns = vim.api.nvim_create_namespace('rediff_inline')

local function to_text(lines)
  if #lines == 0 then
    return ''
  end
  return table.concat(lines, '\n') .. '\n'
end

local function expand_tabs(s, ts)
  local out, col = {}, 0
  for ch in s:gmatch('.') do
    if ch == '\t' then
      local n = ts - (col % ts)
      out[#out + 1] = (' '):rep(n)
      col = col + n
    else
      out[#out + 1] = ch
      col = col + 1
    end
  end
  return table.concat(out)
end

-- Returns hunks as { a_start, a_count, b_start, b_count } (1-based, vim.diff indices).
function M.hunks(base, cur, algorithm)
  return diff(to_text(base), to_text(cur), { result_type = 'indices', algorithm = algorithm })
end

function M.clear(bufnr)
  vim.api.nvim_buf_clear_namespace(bufnr, M.ns, 0, -1)
end

-- Draws the diff and returns the 0-based rows each hunk starts at.
function M.render(bufnr, base, cfg)
  M.clear(bufnr)
  local cur = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local nrows = #cur
  local ts = vim.bo[bufnr].tabstop
  local width = vim.o.columns
  local signs = cfg.signs
  local rows = {}

  local function mark(row, opts)
    opts.priority = opts.priority or 50
    vim.api.nvim_buf_set_extmark(bufnr, M.ns, row, 0, opts)
  end

  for _, h in ipairs(M.hunks(base, cur, cfg.algorithm)) do
    local a_start, a_count, b_start, b_count = h[1], h[2], h[3], h[4]

    local virt
    if a_count > 0 then
      virt = {}
      for i = a_start, a_start + a_count - 1 do
        local text = expand_tabs(base[i] or '', ts)
        local pad = math.max(width - vim.fn.strdisplaywidth(text), 0)
        virt[#virt + 1] = { { text .. (' '):rep(pad), 'RediffDelete' } }
      end
    end

    if b_count > 0 then
      local kind = a_count > 0 and 'Change' or 'Add'
      for row = b_start - 1, b_start + b_count - 2 do
        mark(row, {
          line_hl_group = 'Rediff' .. kind,
          sign_text = signs[kind:lower()],
          sign_hl_group = 'Rediff' .. kind .. 'Sign',
        })
      end
      if virt then
        mark(b_start - 1, { virt_lines = virt, virt_lines_above = true })
      end
      rows[#rows + 1] = b_start - 1
    else
      -- Pure deletion after line b_start (0 means before the first line).
      local above = b_start == 0
      local row = math.min(math.max(b_start - 1, 0), math.max(nrows - 1, 0))
      mark(row, {
        virt_lines = virt,
        virt_lines_above = above,
        sign_text = above and signs.topdelete or signs.delete,
        sign_hl_group = 'RediffDeleteSign',
      })
      rows[#rows + 1] = row
    end
  end
  return rows
end

return M
