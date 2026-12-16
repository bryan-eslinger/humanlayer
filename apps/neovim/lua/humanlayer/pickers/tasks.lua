local M = {}
function M.entries(project)
  local entries, common = {}, require('humanlayer.pickers.common')
  for _, entry in ipairs(require('humanlayer.store').tasks()) do
    if not project or entry.task.projectId == project then
      local statuses = {}
      for _, session in ipairs(entry.sessions) do statuses[#statuses + 1] = session.status end
      local label = entry.task.name .. ' / ' .. entry.project .. ' [' .. table.concat(statuses, ', ') .. ']'
      label = label .. require('humanlayer.store').signals(entry.unread, entry.attention)
      entries[#entries + 1] = common.entry(entry.task.id, label, { entry.task.name, entry.project, #entry.sessions .. ' sessions', 'Enter: choose a session', 'Ctrl-X / Ctrl-V / Ctrl-T: open session in split or tab' })
    end
  end
  return entries
end
function M.open(project)
  return require('humanlayer.pickers.common').open({ title = 'Find tasks', entries = function() return M.entries(project) end,
    select = function(entry, mode) require('humanlayer.pickers.destinations').task(entry.value, mode) end })
end
return M
