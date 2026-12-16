local M = {}
local source = debug.getinfo(1, 'S').source:sub(2)
M.values = {
  node = 'node',
  bridge = vim.fn.fnamemodify(source, ':h:h:h:h') .. '/dist/bridge.js',
  width = 38,
  mappings = {},
  transcriptMappings = { compose = 'c', requests = 'r', queue = 'gq', previous_message = '[m', next_message = ']m', source = 'gs', stop = '<localleader>s' },
  composerMappings = { send = '<C-s>', interrupt = '<localleader>i', stop = '<localleader>s' },
  requestMappings = { select = '<Space>', choices = 'q', previous_question = '[m', next_question = ']m' },
  environment = vim.env.HUMANLAYER_NVIM_ENVIRONMENT,
  apiOrigin = vim.env.HUMANLAYER_NVIM_API_ORIGIN,
  syncOrigin = vim.env.HUMANLAYER_NVIM_SYNC_ORIGIN,
  appOrigin = vim.env.HUMANLAYER_NVIM_APP_ORIGIN,
  externalOpener = {},
  workspaceRoots = {},
}
function M.setup(options)
  M.values = vim.tbl_deep_extend('force', M.values, options or {})
end
return M
