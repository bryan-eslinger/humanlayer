local M = {}
function M.open(taskId, sessionId)
  local store = require('humanlayer.store')
  local session = store.entities['session:' .. (sessionId or vim.b.humanlayer_session or '')]
  taskId, sessionId = taskId or session and session.taskId, sessionId or session and session.id
  if not taskId then
    return require('humanlayer.pickers.common').open({ title = 'Choose task workflow', entries = require('humanlayer.pickers.tasks').entries,
      select = function(row) M.open(row.value) end })
  end
  local context = vim.deepcopy(store.context)
  require('humanlayer.bridge').request('workflow.inspect', { taskId = taskId, sessionId = sessionId }, function(err, read)
    if err or not vim.deep_equal(context, store.context) or store.stale then
      vim.notify('Could not read the workflow. Refresh the task and reconnect.', vim.log.levels.WARN); return
    end
    local common = require('humanlayer.pickers.common')
    local labels = { ['rpi:research-questions'] = 'Research questions', ['rpi:research'] = 'Research', ['rpi:design'] = 'Design discussion', ['rpi:design-prd'] = 'PRD', ['rpi:design-tdd'] = 'TDD', ['rpi:structure'] = 'Structure outline', ['rpi:plan'] = 'Plan', ['rpi:worktree-setup'] = 'Workspace setup', ['rpi:implementation'] = 'Implementation', ['rpi:describe-pr'] = 'Pull request' }
    local next = read.next ~= vim.NIL and read.next or nil
    local current = labels[read.current] or 'Freeform or unlabeled session'
    local rows = { common.entry('current', 'Current phase: ' .. current, { 'Opening this session creates nothing.', 'Configured automatic progression is unchanged.' }) }
    if next then rows[#rows + 1] = common.entry('next', (next.sessionId ~= vim.NIL and next.sessionId and 'Open ' or 'Prepare ') .. (labels[next.label] or next.title), { 'Current phase: ' .. current, 'Suggested next step: ' .. (labels[next.label] or next.title), next.command, 'Select explicitly to open a sibling or choose launch settings.', 'Writing the launch prompt starts the session. Reading and navigation never start it.' }) end
    common.open({ title = 'Task workflow', entries = function() return rows end, select = function(row)
      if row.value == 'current' then require('humanlayer.views').session(read.session.id); return end
      -- Re-read before selection; auto-advance may have created a sibling meanwhile.
      require('humanlayer.bridge').request('workflow.inspect', { taskId = taskId, sessionId = read.session.id }, function(refreshErr, fresh)
        if refreshErr or store.stale or not vim.deep_equal(context, store.context) then return end
        local target = fresh.next ~= vim.NIL and fresh.next or nil
        if not target or target.label ~= next.label then vim.notify('The suggested step changed. Open the workflow again.', vim.log.levels.WARN); return end
        if target.sessionId and target.sessionId ~= vim.NIL then require('humanlayer.views').session(target.sessionId); return end
        local hosts = {}
        for _, host in pairs(store.entities) do
          if host.kind == 'host' and host.online and (fresh.task.workspaceId ~= vim.NIL and fresh.task.workspaceId or host.id == fresh.session.hostId) then
            hosts[#hosts + 1] = common.entry(host.id, host.name)
          end
        end
        common.open({ title = 'Host for next session', entries = function() return hosts end, select = function(host)
          require('humanlayer.bridge').request('tasks.launchOptions', { hostId = host.value }, function(optionsErr, options)
            if optionsErr or store.stale or not vim.deep_equal(context, store.context) then return end
            local input = { taskId = taskId, sessionId = fresh.session.id, target = target.label, hostId = host.value }
            require('humanlayer.launcher').settings(input, options, context, function()
              require('humanlayer.launcher').edit(input, context, { prompt = target.command .. ' .humanlayer/tasks/' .. (fresh.task.slug or '') })
            end)
          end)
        end })
      end)
    end })
  end)
end
return M
