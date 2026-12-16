local M = {}
function M.inspect(request)
  local store = require('humanlayer.store')
  local context = vim.deepcopy(store.context)
  local function valid()
    local current = store.entities['request:' .. request.id]
    return not store.stale and current and current.revision == request.revision and vim.deep_equal(context, store.context)
  end
  if not valid() then vim.notify('Reconnect before opening this request', vim.log.levels.WARN); return end
  require('humanlayer.bridge').request('request.inspect', { requestId = request.id, revision = request.revision }, function(err, detail)
    if err or not detail or not valid() then
      vim.notify('Could not open the request. Refresh the conversation and retry.', vim.log.levels.WARN); return
    end
    local records = {}
    for _, record in ipairs(require('humanlayer.drafts').list(context, 'request:' .. detail.sessionId)) do
      if record.request.inspected.id == detail.id and record.request.inspected.revision == detail.revision then records[#records + 1] = record end
    end
    local function open(record) if valid() then require('humanlayer.request_view').open(detail, record, context) end end
    if #records <= 1 then open(records[1])
    else vim.ui.select(records, { prompt = 'Choose a saved response; other versions are preserved', format_item = function(record) return record.id:sub(1, 8) .. ' - ' .. record.text end }, function(record) if record then open(record) end end) end
  end)
end
function M.recover(session)
  local context = vim.deepcopy(require('humanlayer.store').context)
  if not context then return end
  local records = require('humanlayer.drafts').list(context, 'request:' .. session)
  if #records == 0 then vim.notify('No saved responses for this session'); return end
  vim.ui.select(records, { prompt = 'Recover a response without sending', format_item = function(record)
    return record.request.inspected.name .. ' - ' .. record.id:sub(1, 8) .. ' - ' .. record.text:gsub('\n', ' ')
  end }, function(record)
    if record then require('humanlayer.request_view').open(record.request.inspected, record, context) end
  end)
end
function M.choose(id)
  local requests = {}
  for _, request in ipairs(require('humanlayer.store').attention(id)) do if request.kind == 'request' then table.insert(requests, request) end end
  if #requests == 0 then vim.notify('No pending requests. Use :HumanLayerRequestDrafts to recover saved responses.', vim.log.levels.INFO); return end
  vim.ui.select(requests, { prompt = 'Inspect a request', format_item = function(request) return request.name end }, function(request)
    if request then M.inspect(request) end
  end)
end
return M
