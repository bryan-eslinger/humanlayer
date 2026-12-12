local M = { interests = {}, sessions = {}, ready = false, pending = false, epoch = 0 }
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
  M.subscribe()
  for id in pairs(M.sessions) do M.subscribe_session(id) end
end
function M.disconnected()
  M.epoch = M.epoch + 1
  local launcher = package.loaded['humanlayer.launcher']
  if launcher then launcher.disconnected() end
  M.ready, M.pending = false, false
  require('humanlayer.store').subscription = nil
  for id, entry in pairs(M.sessions) do
    entry.pending, entry.active = false, false
    local detail = require('humanlayer.store').conversations[id]
    if detail then detail.subscription, detail.stale = nil, true end
  end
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
function M.acquire_session(id, key)
  local entry = M.sessions[id] or { interests = {} }
  M.sessions[id] = entry
  entry.interests[key] = true
  require('humanlayer.bridge').ensure()
  M.subscribe_session(id)
end
function M.release_session(id, key)
  local entry = M.sessions[id]
  if not entry then return end
  entry.interests[key] = nil
  if not next(entry.interests) then
    M.sessions[id] = nil
    if M.ready then require('humanlayer.bridge').request('session.close', { sessionId = id }, function() end) end
    require('humanlayer.store').conversations[id] = nil
  end
end
function M.session_event(event)
  local result = require('humanlayer.store').session_event(event)
  if result == 'gap' then
    local entry = M.sessions[event.sessionId]
    if entry then entry.active = false; M.subscribe_session(event.sessionId) end
  elseif result == 'applied' then
    local conversation = package.loaded['humanlayer.conversation']
    if conversation and event.kind == 'upsert' then conversation.invalidate(event.sessionId, event.entity.id) end
    if conversation and event.kind == 'snapshot' then conversation.snapshot(event.sessionId) end
  end
end
return M
