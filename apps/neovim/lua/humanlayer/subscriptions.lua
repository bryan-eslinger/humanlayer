local M = { interests = {}, sessions = {}, diffs = {}, ready = false, pending = false, epoch = 0 }
function M.subscribe()
  if not M.ready or M.pending or not next(M.interests) then return end
  M.pending = true
  local epoch = M.epoch
  require('humanlayer.bridge').request('overview.subscribe', {}, function(err, result)
    if epoch ~= M.epoch then return end
    M.pending = false
    if err then require('humanlayer.bridge').failed(err) return end
    if not next(M.interests) then
      require('humanlayer.bridge').request('overview.close', {}, function() end)
      return
    end
    require('humanlayer.store').begin(result)
  end)
end
function M.acquire(key)
  local was_empty = not next(M.interests)
  M.interests[key] = true
  require('humanlayer.bridge').ensure()
  if was_empty then M.subscribe() end
end
function M.release(key)
  M.interests[key] = nil
  if not next(M.interests) and M.ready then
    require('humanlayer.bridge').request('overview.close', {}, function() end)
    require('humanlayer.store').subscription = nil
    require('humanlayer.store').status('offline')
  end
end
function M.connected()
  M.ready = true
  if package.loaded['humanlayer.queue_view'] then require('humanlayer.queue_view').connected() end
  M.subscribe()
  M.reconcile_sessions()
  for id in pairs(M.diffs) do M.subscribe_diff(id) end
  if package.loaded['humanlayer.review'] then require('humanlayer.review').connected() end
  if package.loaded['humanlayer.artifacts'] then require('humanlayer.artifacts').connected() end
end
function M.disconnected()
  if package.loaded['humanlayer.queue_view'] then require('humanlayer.queue_view').disconnected() end
  M.epoch = M.epoch + 1
  if package.loaded['humanlayer.review'] then require('humanlayer.review').disconnected() end
  if package.loaded['humanlayer.artifacts'] then require('humanlayer.artifacts').disconnected() end
  local launcher = package.loaded['humanlayer.launcher']
  if launcher then launcher.disconnected() end
  local diff = package.loaded['humanlayer.diff']
  if diff then diff.disconnected() end
  for id, entry in pairs(M.diffs) do
    entry.pending, entry.active = false, false
    entry.open = {}
    local detail = require('humanlayer.store').diffs[id]
    if detail then detail.subscription, detail.stale = nil, true end
  end
  M.ready, M.pending = false, false
  require('humanlayer.store').subscription = nil
  for id, entry in pairs(M.sessions) do
    entry.pending, entry.active = false, false
    local detail = require('humanlayer.store').conversations[id]
    if detail then detail.subscription, detail.stale, detail.staging = nil, true, nil end
  end
end
function M.subscribe_diff(id)
  local entry = M.diffs[id]
  if not M.ready or not entry or entry.pending then return end
  if entry.active then
    for viewId in pairs(entry.views) do
      if not entry.open[viewId] then
        local view = require('humanlayer.diff').views[viewId]
        if view and not view.historical then
          entry.open[viewId] = true
          require('humanlayer.bridge').request('diff.open', { taskId = id, viewId = viewId, repoId = view.repoId, path = view.path }, function(err)
            if err then entry.open[viewId] = nil end
          end)
        end
      end
    end
    return
  end
  entry.pending = true
  local epoch = M.epoch
  require('humanlayer.bridge').request('diff.subscribe', { taskId = id }, function(err, result)
    if epoch ~= M.epoch or M.diffs[id] ~= entry then return end
    entry.pending = false
    if err then
      require('humanlayer.store').diffs[id] = { files = {}, availability = 'error', stale = true }
      require('humanlayer.store').changed()
      return
    end
    entry.active = true
    require('humanlayer.store').diffs[id] = { files = {}, subscription = result, seq = 0, stale = true }
    M.subscribe_diff(id)
  end)
end
function M.acquire_diff(id, owner)
  local entry = M.diffs[id] or { views = {}, open = {} }
  if owner then entry.owners = entry.owners or {}; entry.owners[owner] = true else entry.tree = true end
  M.diffs[id] = entry
  require('humanlayer.subscriptions').acquire('diff:' .. id)
  M.subscribe_diff(id)
end
local function release_diff(id)
  local entry = M.diffs[id]
  if not entry or entry.tree or next(entry.views) or next(entry.owners or {}) then return end
  M.diffs[id] = nil
  if M.ready then require('humanlayer.bridge').request('diff.close', { taskId = id }, function() end) end
  require('humanlayer.store').diffs[id] = nil
  M.release('diff:' .. id)
end
function M.release_diff(id, owner)
  if M.diffs[id] then
    if owner then (M.diffs[id].owners or {})[owner] = nil else M.diffs[id].tree = false end
    release_diff(id)
  end
end
function M.acquire_diff_view(id, viewId)
  local entry = M.diffs[id] or { views = {}, open = {} }
  M.diffs[id] = entry
  entry.views[viewId] = true
  M.acquire('diff:' .. id)
  M.subscribe_diff(id)
end
function M.release_diff_view(id, viewId)
  local entry = M.diffs[id]
  if not entry then return end
  entry.views[viewId], entry.open[viewId] = nil, nil
  if M.ready then require('humanlayer.bridge').request('diff.closeView', { taskId = id, viewId = viewId }, function() end) end
  release_diff(id)
end
function M.diff_event(event)
  local store = require('humanlayer.store')
  local detail = store.diffs[event.taskId]
  local active = detail and detail.subscription
  if not active or event.subscriptionId ~= active.subscriptionId or event.generation ~= active.generation or event.seq <= detail.seq then return end
  if event.seq ~= detail.seq + 1 then
    detail.stale = true
    local entry = M.diffs[event.taskId]
    if entry then entry.active, entry.open = false, {}; M.subscribe_diff(event.taskId) end
    return
  end
  detail.seq = event.seq
  if event.kind == 'snapshot' then
    detail.files, detail.availability, detail.stale = event.files, event.availability, false
  elseif event.kind == 'comparison' then require('humanlayer.diff').update(event)
  elseif event.kind == 'unavailable' then
    detail.availability, detail.stale = event.availability, true
    for viewId in pairs((M.diffs[event.taskId] or {}).views or {}) do require('humanlayer.diff').update({ viewId = viewId, availability = event.availability }) end
  end
  store.changed()
end
function M.event(event)
  if require('humanlayer.store').apply(event) == 'gap' then
    require('humanlayer.store').subscription = nil
    M.subscribe()
  end
end
function M.subscribe_session(id)
  local entry = M.sessions[id]
  if not M.ready or not entry or entry.pending or entry.active then return end
  entry.pending = true
  local epoch = M.epoch
  require('humanlayer.bridge').request('session.open', { sessionId = id }, function(err, result)
    if epoch ~= M.epoch or M.sessions[id] ~= entry then return end
    entry.pending = false
    if err then require('humanlayer.bridge').failed(err); return end
    entry.active = true
    require('humanlayer.store').begin_session(id, result)
  end)
end
function M.reconcile_sessions()
  local displayed = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local id = vim.b[vim.api.nvim_win_get_buf(win)].humanlayer_session
    if id then displayed[id] = true end
  end
  for id, entry in pairs(M.sessions) do
    if not displayed[id] then
      M.sessions[id] = nil
      if M.ready then require('humanlayer.bridge').request('session.close', { sessionId = id }, function() end) end
      local detail = require('humanlayer.store').conversations[id]
      if detail then detail.subscription, detail.staging, detail.stale = nil, nil, true end
    end
  end
  for id in pairs(displayed) do
    M.sessions[id] = M.sessions[id] or { interests = {} }
    M.subscribe_session(id)
  end
end
function M.schedule_sessions()
  if M.visibility_pending then return end
  M.visibility_pending = true
  vim.schedule(function() M.visibility_pending = false; M.reconcile_sessions() end)
end
function M.acquire_session(id, key)
  local buffer = tonumber(key:match(':(%d+)$'))
  assert(buffer, 'Session interests require a buffer owner')
  vim.b[buffer].humanlayer_session = id
  require('humanlayer.bridge').ensure()
  M.schedule_sessions()
end
function M.release_session(id, key)
  local buffer = tonumber(key:match(':(%d+)$'))
  if buffer and vim.api.nvim_buf_is_valid(buffer) then vim.b[buffer].humanlayer_session = nil end
  M.schedule_sessions()
end
function M.session_event(event)
  local result = require('humanlayer.store').session_event(event)
  if result == 'gap' then
    local entry = M.sessions[event.sessionId]
    if entry then entry.active = false; M.subscribe_session(event.sessionId) end
  end
end
vim.api.nvim_create_autocmd({ 'BufWinEnter', 'BufWinLeave', 'BufEnter', 'WinClosed', 'TabEnter', 'TabClosed' }, { callback = M.schedule_sessions })
return M
