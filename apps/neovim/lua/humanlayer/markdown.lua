local M = {}
function M.check()
  local ok, renderer = pcall(require, 'render-markdown')
  if not ok or type(renderer.render) ~= 'function' then
    error('Install render-markdown.nvim with its render API before opening a conversation. See :help humanlayer-setup.')
  end
  for _, language in ipairs({ 'markdown', 'markdown_inline' }) do
    local loaded = pcall(vim.treesitter.language.add, language)
    if not loaded then error('Install the ' .. language .. ' Tree-sitter parser. See :help humanlayer-setup.') end
  end
  return renderer
end
function M.attach(buffer)
  local renderer = M.check()
  vim.cmd('runtime plugin/render-markdown.lua')
  vim.treesitter.language.register('markdown', 'humanlayer.markdown')
  vim.treesitter.start(buffer, 'markdown')
  vim.b[buffer].humanlayer_source = false
  renderer.render({ buf = buffer, config = {
    enabled = true, heading = { icons = { '' }, sign = false },
    code = { language_icon = false }, sign = { enabled = false },
    bullet = { icons = { '-' } }, link = { image = '', email = '', hyperlink = '' },
    pipe_table = { wrap = false }, win_options = { concealcursor = { default = '', rendered = 'nc' } },
  } })
  vim.bo[buffer].filetype = 'humanlayer.markdown'
  vim.api.nvim_create_autocmd({ 'BufWinEnter', 'CursorMoved', 'WinScrolled', 'TextChanged' }, {
    buffer = buffer, callback = function() M.refresh(buffer) end,
  })
end
function M.refresh(buffer)
  local renderer = require('render-markdown')
  renderer.render({ buf = buffer })
end
function M.toggle(buffer)
  vim.b[buffer].humanlayer_source = not vim.b[buffer].humanlayer_source
  vim.api.nvim_buf_call(buffer, function() require('render-markdown').set_buf(not vim.b[buffer].humanlayer_source) end)
  M.refresh(buffer)
end
return M
