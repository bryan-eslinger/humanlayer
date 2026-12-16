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
  for _, conversation in pairs(M.conversations) do conversation.stale, conversation.staging = true, nil end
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
    local transcript_view = package.loaded['humanlayer.transcript_view']
    if transcript_view then transcript_view.projections = {} end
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
  M.conversations[id] = { entities = previous and previous.entities or {}, subscription = subscription, seq = 0, snapshot = false, stale = true, loading = true }
  M.changed()
end
function M.session_event(event)
  local detail = M.conversations[event.sessionId]
  local active = detail and detail.subscription
  if not active or event.subscriptionId ~= active.subscriptionId or event.generation ~= active.generation then return 'ignored' end
  local function gap()
    detail.stale, detail.staging, detail.loading = true, nil, true
    M.changed()
    return 'gap'
  end
  if type(event.seq) ~= 'number' or event.seq % 1 ~= 0 then return gap() end
  if event.seq <= detail.seq then return 'ignored' end
  if event.seq ~= detail.seq + 1 then return gap() end
  if event.kind == 'begin' then
    if type(event.updateId) ~= 'string' or type(event.count) ~= 'number' or event.count < 0 or event.count % 1 ~= 0 then return gap() end
    local mode = event.mode or 'snapshot'
    if detail.staging or (mode ~= 'snapshot' and mode ~= 'changes') or (mode == 'changes' and not detail.snapshot) then return gap() end
    if event.coverage and (type(event.coverage) ~= 'table' or not vim.tbl_contains({ 'loading', 'complete', 'degraded' }, event.coverage.history) or not vim.tbl_contains({ 'connecting', 'ready', 'degraded' }, event.coverage.live) or type(event.coverage.incomplete) ~= 'boolean') then return gap() end
    detail.staging = { id = event.updateId, count = event.count, index = 1, chunks = {}, bytes = 0, entities = mode == 'changes' and vim.tbl_extend('force', {}, detail.entities) or {}, touched = {}, mode = mode, coverage = event.coverage }
  else
    local stage = detail.staging
    if not stage or event.updateId ~= stage.id then return gap() end
    if event.kind == 'chunk' then
      if event.index ~= stage.index or event.index > stage.count or event.offset ~= stage.bytes or type(event.data) ~= 'string' or #event.data > 24 * 1024 or type(event.complete) ~= 'boolean' then return gap() end
      table.insert(stage.chunks, event.data)
      stage.bytes = stage.bytes + #event.data
      if event.complete then
        local ok, entity = pcall(vim.json.decode, table.concat(stage.chunks))
        if not ok or type(entity) ~= 'table' or type(entity.id) ~= 'string' or stage.touched[entity.id] then return gap() end
        stage.touched[entity.id] = true
        if entity.kind == 'append' then
          local before = stage.entities[entity.id]
          if stage.mode ~= 'changes' or not before or before.state ~= 'partial' or type(before.text) ~= 'string' or type(entity.text) ~= 'string' or entity.expectedBytes ~= #before.text or vim.str_utfindex(entity.text) == nil then return gap() end
          entity = vim.tbl_extend('force', before, { text = before.text .. entity.text })
        end
        if type(entity.order) ~= 'number' or (entity.state ~= 'persisted' and entity.state ~= 'partial') or (entity.parentToolUseId ~= vim.NIL and type(entity.parentToolUseId) ~= 'string') then return gap() end
        local text_event = entity.kind == 'message' or entity.kind == 'thinking' or entity.kind == 'system' or entity.kind == 'toolResult'
        if not ((text_event and type(entity.text) == 'string') or (entity.kind == 'toolCall' and type(entity.inputText) == 'string' and type(entity.name) == 'string' and type(entity.toolUseId) == 'string')) then return gap() end
        if entity.kind == 'message' and type(entity.role) ~= 'string' then return gap() end
        if entity.kind == 'toolResult' and entity.toolUseId ~= vim.NIL and type(entity.toolUseId) ~= 'string' then return gap() end
        stage.entities[entity.id] = entity
        stage.index, stage.chunks, stage.bytes = stage.index + 1, {}, 0
      end
    elseif event.kind == 'commit' then
      if stage.index ~= stage.count + 1 or stage.bytes ~= 0 then return gap() end
      if stage.mode == 'snapshot' then
        for id, entity in pairs(detail.entities) do
          if entity.state == 'partial' and not stage.entities[id] then stage.entities[id] = entity end
        end
      end
      detail.entities = stage.entities
      detail.coverage = stage.coverage
      detail.staging, detail.loading, detail.stale, detail.snapshot = nil, stage.coverage and stage.coverage.history == 'loading' or false, stage.coverage and stage.coverage.history ~= 'complete' or false, true
    else return gap() end
  end
  detail.seq = event.seq
  if event.kind == 'commit' then M.changed() end
  return event.kind == 'commit' and 'applied' or 'staged'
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
