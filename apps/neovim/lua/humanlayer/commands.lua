local M = {}
function M.run(action)
  local actions = {
    open = function() require('humanlayer.tree').open() end,
    toggle = function() require('humanlayer.tree').toggle() end,
    tasks = function() require('humanlayer.pickers.tasks').open() end,
    restart = function() require('humanlayer.bridge').restart() end,
    hosts = function() vim.notify('Use the HumanLayer app to inspect hosts', vim.log.levels.INFO) end,
  }
  if actions[action] then actions[action]()
  else vim.notify('Choose open, toggle, tasks, hosts, or restart', vim.log.levels.ERROR) end
end
return M
