local M = { rows = {} }
function M.entries()
  local store, rows = require('humanlayer.store'), {}
  for _, entry in ipairs(store.tasks()) do
    for _, session in ipairs(entry.sessions) do
      local attention = store.attention(session.id)
      local unread = require('humanlayer.unread').sessions[session.id]
      if unread or #attention > 0 then
        local labels = {}
        for _, request in ipairs(attention) do table.insert(labels, request.name) end
        table.insert(rows, { sessionId = session.id, label = entry.project .. ' / ' .. entry.task.name .. ' / ' .. session.name ..
          ' [' .. session.status .. ']' .. store.signals(unread, #attention) .. (#labels > 0 and ' - ' .. table.concat(labels, ', ') or '') })
      end
    end
  end
  return rows
end
function M.render()
  if not M.buffer or not vim.api.nvim_buf_is_valid(M.buffer) then return end
  local store = require('humanlayer.store')
  local lines = { 'Needs you' .. (store.stale and ' (stale)' or ''), 'Enter: open originating session', '' }
  M.rows = M.entries()
  for _, row in ipairs(M.rows) do table.insert(lines, (row.label:gsub('[%c]', ' '))) end
  if #M.rows == 0 then table.insert(lines, 'No unread activity or pending requests') end
  require('humanlayer.views').write(M.buffer, lines)
end
function M.activate()
  local row = M.rows[vim.api.nvim_win_get_cursor(0)[1] - 3]
  if row then require('humanlayer.views').session(row.sessionId) end
end
function M.open()
  if not M.buffer or not vim.api.nvim_buf_is_valid(M.buffer) then
    M.buffer = require('humanlayer.views').buffer('humanlayer://needs-you')
    local release = require('humanlayer.store').watch(M.render)
    vim.keymap.set('n', '<CR>', M.activate, { buffer = M.buffer, desc = 'Open originating session' })
    vim.api.nvim_create_autocmd('BufWipeout', { buffer = M.buffer, once = true, callback = function()
      release()
      require('humanlayer.subscriptions').release('needs-you')
      M.buffer = nil
    end })
  end
  require('humanlayer.subscriptions').acquire('needs-you')
  M.render()
  require('humanlayer.views').content(M.buffer)
end
return M
