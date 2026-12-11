local M = {}
function M.refresh()
  for group, link in pairs({ HumanLayerTitle = 'Title', HumanLayerProject = 'Directory',
    HumanLayerTask = 'Normal', HumanLayerSession = 'Identifier', HumanLayerStale = 'WarningMsg',
    HumanLayerMuted = 'Comment', HumanLayerUnread = 'Special', HumanLayerAttention = 'WarningMsg' }) do
    vim.api.nvim_set_hl(0, group, { default = true, link = link })
  end
end
local group = vim.api.nvim_create_augroup('HumanLayerHighlights', { clear = true })
vim.api.nvim_create_autocmd('ColorScheme', { group = group, callback = M.refresh })
M.refresh()
return M
