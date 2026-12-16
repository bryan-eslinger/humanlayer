local M = {}
function M.run(action)
  local actions = {
    workflow = function() require('humanlayer.pickers.workflow').open() end,
    launch_drafts = function() require('humanlayer.launcher').recover() end,
    search = function() require('humanlayer.pickers.content').open() end,
    search_conversations = function() require('humanlayer.pickers.content').open('conversation') end,
    search_artifacts = function() require('humanlayer.pickers.content').open('artifacts') end,
    search_code = function() require('humanlayer.pickers.content').open('code') end,
    open = function() require('humanlayer.pickers.tasks').open() end,
    tree = function() require('humanlayer.tree').open() end,
    queue = function() require('humanlayer.queue_view').open() end,
    toggle = function() require('humanlayer.tree').toggle() end,
    tasks = function() require('humanlayer.pickers.tasks').open() end,
    projects = function() require('humanlayer.pickers.destinations').open('projects') end,
    sessions = function() require('humanlayer.pickers.destinations').open('sessions') end,
    artifacts = function() require('humanlayer.pickers.destinations').open('artifacts') end,
    changes = function() require('humanlayer.pickers.destinations').open('changes') end,
    requests = function() require('humanlayer.pickers.collections').open('requests') end,
    queues = function() require('humanlayer.pickers.collections').open('queues') end,
    threads = function() require('humanlayer.pickers.collections').open('threads') end,
    drafts = function() require('humanlayer.pickers.collections').open('drafts') end,
    actions = function() require('humanlayer.pickers.collections').open('actions') end,
    task_actions = function()
      local store = require('humanlayer.store')
      local session = store.entities['session:' .. (vim.b.humanlayer_session or '')]
      if session then require('humanlayer.task_actions').choose(session.taskId, session.id, true)
      else require('humanlayer.pickers.common').open({ title = 'Choose task to manage', entries = require('humanlayer.pickers.tasks').entries,
        select = function(row) require('humanlayer.task_actions').choose(row.value, nil, true) end }) end
    end,
    needs_you = function() require('humanlayer.needs_you').open() end,
    restart = function() require('humanlayer.bridge').restart() end,
    hosts = function() require('humanlayer.pickers.hosts').open() end,
    create = function() require('humanlayer.launcher').start() end,
    archived = function() require('humanlayer.task_actions').archived() end,
    review = function() require('humanlayer.review').open() end,
    orchestrator = function() require('humanlayer.orchestrator').choose() end,
  }
  if actions[action] then actions[action]()
  else vim.notify('Choose a HumanLayer action using command completion.', vim.log.levels.ERROR) end
end
return M
