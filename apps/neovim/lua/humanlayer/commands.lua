local M = {}
function M.run(action)
  local actions = {
    open = function() require('humanlayer.tree').open() end,
    queue = function() require('humanlayer.queue_view').open() end,
    toggle = function() require('humanlayer.tree').toggle() end,
    tasks = function() require('humanlayer.pickers.tasks').open() end,
    needs_you = function() require('humanlayer.needs_you').open() end,
    restart = function() require('humanlayer.bridge').restart() end,
    hosts = function() require('humanlayer.pickers.hosts').open() end,
    create = function() require('humanlayer.launcher').start() end,
    archived = function() require('humanlayer.task_actions').archived() end,
    review = function() require('humanlayer.review').open() end,
    orchestrator = function() require('humanlayer.orchestrator').choose() end,
  }
  if actions[action] then actions[action]()
  else vim.notify('Choose open, toggle, tasks, needs_you, hosts, create, archived, review, orchestrator, or restart', vim.log.levels.ERROR) end
end
return M
