local M = {}
local function store() return require('humanlayer.store') end
local function entry(...) return require('humanlayer.pickers.common').entry(...) end
function M.sessions(task)
  local rows = {}
  for _, row in ipairs(store().tasks()) do
    if not task or row.task.id == task then
      for _, session in ipairs(row.sessions) do
        rows[#rows + 1] = entry(session.id, row.project .. ' / ' .. row.task.name .. ' / ' .. session.name .. ' [' .. session.status .. ']',
          { session.name, row.project .. ' / ' .. row.task.name, session.status, session.activity or 'No activity summary',
            session.queuedCount and (session.queuedCount .. ' queued messages') or 'Queue count unavailable',
            'Enter: reuse HumanLayer area', 'Ctrl-X: split | Ctrl-V: vertical split | Ctrl-T: tab' })
      end
    end
  end
  return rows
end
function M.task(id, mode)
  local rows = M.sessions(id)
  if #rows == 1 then require('humanlayer.views').session(rows[1].value, mode)
  else M.open('sessions', id, mode) end
end
function M.open(kind, task, requested_mode)
  if kind == 'projects' or kind == 'sessions' then
    return require('humanlayer.pickers.common').open({ title = kind == 'projects' and 'Find projects' or 'Find sessions', entries = function()
      if kind == 'sessions' then return M.sessions(task) end
      local rows = {}
      for _, project in pairs(store().entities) do
        if project.kind == 'project' then rows[#rows + 1] = entry(project.id, project.name, { project.name, 'Enter: find tasks in this project' }) end
      end
      table.sort(rows, function(a, b) return a.ordinal < b.ordinal end)
      return rows
    end, select = function(row, mode)
      if kind == 'projects' then require('humanlayer.pickers.tasks').open(row.value)
      else require('humanlayer.views').session(row.value, mode or requested_mode) end
    end })
  end
  if not task then
    return require('humanlayer.pickers.common').open({ title = 'Choose task for ' .. kind, entries = require('humanlayer.pickers.tasks').entries,
      select = function(row) M.open(kind, row.value) end })
  end
  local artifacts = kind == 'artifacts'
  local title = artifacts and 'Find artifacts' or 'Find captured changed files'
  local function rows()
    if not store().entities['task:' .. task] then return {} end
    local detail = artifacts and store().artifacts[task] or store().diffs[task]
    local result = {}
    for _, item in ipairs(detail and (artifacts and detail.entities or detail.files) or {}) do
      local label = artifacts and item.fileName or ((item.repoDisplayName or item.repoId) .. ': ' .. item.path)
      local row = entry(item.id, label, { label, (store().entities['task:' .. task] or {}).name or task,
        detail.stale and 'Metadata stale - wait for refresh' or 'Captured content opens only after selection',
        artifacts and 'Text opens natively; visual artifacts use an explicit external viewer' or 'Captured changed file, not a full repository snapshot' })
      row.item = item; result[#result + 1] = row
    end
    table.sort(result, function(a, b) return a.ordinal < b.ordinal end)
    return result
  end
  return require('humanlayer.pickers.common').open({ title = title .. ' / ' .. (store().entities['task:' .. task] or {}).name,
    entries = rows,
    acquire = function(_, owner)
      if artifacts then require('humanlayer.artifacts').acquire(task, owner)
      else require('humanlayer.subscriptions').acquire_diff(task, owner) end
    end,
    release = function(owner)
      if artifacts then require('humanlayer.artifacts').release(task, owner)
      else require('humanlayer.subscriptions').release_diff(task, owner) end
    end,
    select = function(row)
      local detail = artifacts and store().artifacts[task] or store().diffs[task]
      if not detail or detail.stale then vim.notify('Refresh this task before opening captured content.', vim.log.levels.WARN); return end
      if artifacts then require('humanlayer.artifacts').open(task, row.value)
      else require('humanlayer.diff').open(task, row.item) end
    end })
end
return M
