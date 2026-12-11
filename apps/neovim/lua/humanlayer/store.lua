local M = { entities = {}, stale = true, state = 'offline', listeners = {} }
function M.changed()
  for callback in pairs(M.listeners) do callback() end
end
function M.watch(callback)
  M.listeners[callback] = true
  return function() M.listeners[callback] = nil end
end
function M.status(state)
  M.state, M.stale = state, true
  M.changed()
end
function M.identity(identity)
  if M.context and not vim.deep_equal(M.context, identity) then M.entities = {} end
  M.context = identity
  M.changed()
end
function M.begin(subscription)
  M.subscription = subscription
  M.seq, M.snapshot = 0, false
  M.stale = true
end
function M.apply(event)
  local active = M.subscription
  if not active or event.subscriptionId ~= active.subscriptionId or event.generation ~= active.generation then
    return 'ignored'
  end
  if event.seq <= M.seq then return 'ignored' end
  if event.seq ~= M.seq + 1 or (not M.snapshot and event.kind ~= 'snapshot') then
    M.status('offline')
    return 'gap'
  end
  if event.kind == 'snapshot' then
    M.entities = {}
    for _, entity in ipairs(event.entities) do M.entities[entity.kind .. ':' .. entity.id] = entity end
    M.snapshot, M.stale, M.state = true, false, 'ready'
  elseif event.kind == 'upsert' then
    local entity = event.entity
    M.entities[entity.kind .. ':' .. entity.id] = entity
  elseif event.kind == 'remove' then
    M.entities[event.entityId] = nil
  else
    M.status('offline')
    return 'gap'
  end
  M.seq = event.seq
  M.changed()
  return 'applied'
end
function M.tasks()
  local tasks = {}
  for _, entity in pairs(M.entities) do
    if entity.kind == 'task' then
      local project = type(entity.projectId) == 'string' and M.entities['project:' .. entity.projectId] or nil
      local sessions = {}
      for _, session in pairs(M.entities) do
        if session.kind == 'session' and session.taskId == entity.id then table.insert(sessions, session) end
      end
      table.sort(sessions, function(a, b) return a.id < b.id end)
      table.insert(tasks, { task = entity, project = project and project.name or 'Other tasks', sessions = sessions })
    end
  end
  table.sort(tasks, function(a, b)
    if a.project ~= b.project then return a.project < b.project end
    if a.task.name ~= b.task.name then return a.task.name < b.task.name end
    return a.task.id < b.task.id
  end)
  return tasks
end
return M
