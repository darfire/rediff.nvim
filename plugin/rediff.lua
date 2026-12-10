if vim.g.loaded_rediff then
  return
end
vim.g.loaded_rediff = true

if vim.fn.has('nvim-0.10') == 0 then
  vim.notify('rediff: requires Neovim 0.10+', vim.log.levels.WARN)
  return
end

vim.api.nvim_create_user_command('Rediff', function(o)
  local rediff = require('rediff')
  rediff.init()
  rediff.command(o)
end, {
  nargs = '*',
  range = true,
  desc = 'Code review diff and comments',
  complete = function(...)
    return require('rediff').complete(...)
  end,
})
