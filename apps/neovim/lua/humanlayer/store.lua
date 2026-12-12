local M = { entities = {}, conversations = {}, diffs = {}, artifacts = {}, reviews = {}, stale = true, state = 'offline', listeners = {} }
function M.changed()
  for callback in pairs(M.listeners) do callback() end
end
function M.watch(callback)
  M.listeners[callback] = true
  return function() M.listeners[callback] = nil end
end
function M.status(state)
  M.state, M.stale = state, true
  for _, conversation in pairs(M.conversations) do conversation.stale = true end
  M.changed()
end
function M.identity(identity)
  if M.context and not vim.deep_equal(M.context, identity) then
    M.entities, M.conversations = {}, {}
    M.reviews = {}
    M.artifacts = {}
    if package.loaded['humanlayer.artifacts'] then require('humanlayer.artifacts').reset() end
    if package.loaded['humanlayer.review'] then require('humanlayer.review').disconnected() end
    local diff = package.loaded['humanlayer.diff']
    if diff then diff.reset() end
    require('humanlayer.subscriptions').diffs = {}
    M.diffs = {}
    require('humanlayer.unread').reset()
    local requests = package.loaded['humanlayer.requests']
    if requests then requests.outcomes = {} end
    local actions = package.loaded['humanlayer.task_actions']
    if actions then actions.pending, actions.uncertain = {}, {} end
    M.diff_unavailable = {}
    local conversation = package.loaded['humanlayer.conversation']
    if conversation then conversation.details, conversation.expanded = {}, {} end
  end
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
    local previous_tasks = {}
    for _, entity in pairs(M.entities) do if entity.kind == 'task' then previous_tasks[entity.id] = true end end
    M.entities = {}
    for _, entity in ipairs(event.entities) do
      M.entities[entity.kind .. ':' .. entity.id] = entity
      if entity.kind == 'task' then previous_tasks[entity.id] = nil end
    end
    for id in pairs(previous_tasks) do
      if require('humanlayer.subscriptions').diffs[id] then require('humanlayer.task_actions').invalidate(id) end
    end
    M.snapshot, M.stale, M.state = true, false, 'ready'
  elseif event.kind == 'upsert' then
    local entity = event.entity
    require('humanlayer.unread').observe(M.entities[entity.kind .. ':' .. entity.id], entity)
    M.entities[entity.kind .. ':' .. entity.id] = entity
  elseif event.kind == 'remove' then
    M.entities[event.entityId] = nil
    local task_id = event.entityId:match('^task:(.*)$')
    if task_id and require('humanlayer.subscriptions').diffs[task_id] then require('humanlayer.task_actions').invalidate(task_id) end
    local id = event.entityId:match('^session:(.*)$')
    if id then require('humanlayer.unread').sessions[id] = nil end
  else
    M.status('offline')
    return 'gap'
  end
  M.seq = event.seq
  M.changed()
  return 'applied'
end
function M.begin_session(id, subscription)
  local previous = M.conversations[id]
  M.conversations[id] = { entities = previous and previous.entities or {}, subscription = subscription, seq = 0, snapshot = false, stale = true }
end
function M.session_event(event)
  local detail = M.conversations[event.sessionId]
  local active = detail and detail.subscription
  if not active or event.subscriptionId ~= active.subscriptionId or event.generation ~= active.generation then return 'ignored' end
  if event.seq <= detail.seq then return 'ignored' end
  if event.seq ~= detail.seq + 1 or (not detail.snapshot and event.kind ~= 'snapshot') then
    detail.stale = true
    M.changed()
    return 'gap'
  end
  if event.kind == 'snapshot' then
    detail.entities = {}
    for _, entity in ipairs(event.entities) do detail.entities[entity.id] = entity end
    detail.snapshot, detail.stale = true, false
  elseif event.kind == 'upsert' then detail.entities[event.entity.id] = event.entity
  elseif event.kind == 'remove' then detail.entities[event.entityId] = nil
  else return 'gap' end
  detail.seq = event.seq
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
      local unread, attention = false, 0
      for _, session in ipairs(sessions) do
        unread = unread or require('humanlayer.unread').sessions[session.id] == true
        attention = attention + #M.attention(session.id)
      end
      table.insert(tasks, { task = entity, project = project and project.name or 'Other tasks', sessions = sessions, unread = unread, attention = attention })
    end
  end
  table.sort(tasks, function(a, b)
    if a.project ~= b.project then return a.project < b.project end
    if a.task.name ~= b.task.name then return a.task.name < b.task.name end
    return a.task.id < b.task.id
  end)
  return tasks
end
function M.attention(id)
  local result = {}
  for _, entity in pairs(M.entities) do
    if entity.kind == 'request' and entity.sessionId == id then table.insert(result, entity) end
  end
  local session = M.entities['session:' .. id]
  if session and (session.status == 'Failed' or session.status == 'Stalled') then
    table.insert(result, { id = 'failure:' .. id, sessionId = id, taskId = session.taskId, name = session.status .. ' - inspect the conversation' })
  end
  table.sort(result, function(a, b) return a.id < b.id end)
  return result
end
function M.signals(unread, attention)
  return (unread and ' [Unread]' or '') .. (attention > 0 and ' [Needs you: ' .. attention .. ']' or '')
end
return M
