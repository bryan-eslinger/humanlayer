local M = {}
function M.setup(options)
  local config = require('humanlayer.config')
  config.setup(options)
  for action, mapping in pairs(config.values.mappings) do
    if mapping and mapping ~= '' then
      vim.keymap.set('n', mapping, function() require('humanlayer.commands').run(action) end, { desc = 'HumanLayer: ' .. action })
    end
  end
end
function M.status() return require('humanlayer.needs_you').status() end
for _, action in ipairs({ 'open', 'tree', 'toggle', 'tasks', 'projects', 'sessions', 'artifacts', 'changes', 'requests', 'queues', 'threads', 'drafts', 'actions', 'task_actions', 'queue', 'needs_you', 'hosts', 'create', 'archived', 'review', 'orchestrator', 'restart' }) do
  M[action] = function() require('humanlayer.commands').run(action) end
end
return M
