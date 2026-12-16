local M = {}
function M.entries()
  local store, rows = require('humanlayer.store'), {}
  local common = require('humanlayer.pickers.common')
  for _, task in ipairs(store.tasks()) do
    for _, session in ipairs(task.sessions) do
      local prefix = task.project .. ' / ' .. task.task.name .. ' / ' .. session.name
      local function add(id, label, request)
        local row = common.entry(id, prefix .. ' - ' .. label, { prefix, label, request and 'Enter: inspect this request without answering' or 'Enter: open originating session' })
        row.sessionId, row.request = session.id, request
        rows[#rows + 1] = row
      end
      if require('humanlayer.unread').sessions[session.id] then add('unread:' .. session.id, 'Unread completed turn') end
      for _, item in ipairs(store.attention(session.id)) do add(item.id, item.name, item.kind == 'request' and item or nil) end
    end
  end
  return rows
end
function M.count() return #M.entries() end
function M.status() return 'Needs you: ' .. M.count() end
function M.open()
  return require('humanlayer.pickers.common').open({ title = 'Needs you', entries = M.entries, select = function(row, mode)
    if row.request then require('humanlayer.requests').inspect(row.request)
    else require('humanlayer.views').session(row.sessionId, mode) end
  end })
end
return M
