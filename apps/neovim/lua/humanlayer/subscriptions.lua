local M = { interests = {}, ready = false, pending = false, epoch = 0 }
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
end
function M.disconnected()
  M.epoch = M.epoch + 1
  M.ready, M.pending = false, false
  require('humanlayer.store').subscription = nil
end
function M.event(event)
  if require('humanlayer.store').apply(event) == 'gap' then
    require('humanlayer.store').subscription = nil
    M.subscribe()
  end
end
return M
