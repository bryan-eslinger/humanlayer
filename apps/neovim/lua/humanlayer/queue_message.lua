local M = { entries = {} }
local edit = require('humanlayer.queue_edit')
local function view() return require('humanlayer.queue_view') end
local function find(messages, id) for _, message in ipairs(messages) do if message.id == id then return message end end end
function M.open(list, id, saved)
  local key = list.key .. ':' .. id
  if saved then key = key .. ':' .. require('humanlayer.state_paths').id() end
  if M.entries[key] and vim.api.nvim_buf_is_valid(M.entries[key].buffer) then
    vim.cmd('belowright split'); vim.api.nvim_win_set_buf(0, M.entries[key].buffer); return M.entries[key]
  end
  local message = saved and saved.queue.baseline[1] or find(list.model.baseline, id)
  if not message then return end
  local drafts = require('humanlayer.drafts')
  local heads = drafts.list(list.draft.context, 'queue-message:' .. list.sessionId .. ':' .. id)
  local function open(record)
    list.model.editors = list.model.editors or {}; list.model.editors[id] = true; view().persist(list)
    local draft = drafts.new(list.draft.context, 'queue-message:' .. list.sessionId .. ':' .. id, record)
    local model = edit.restore({ message }, draft.queue)
    model.text, model.messageId = model.text or message.content, id
    local buffer = vim.api.nvim_create_buf(true, false)
    local entry = { key = key, sessionId = list.sessionId, messageId = id, buffer = buffer, draft = draft, model = model }
    M.entries[key] = entry
    vim.api.nvim_buf_set_name(buffer, 'humanlayer://queued-message/' .. id .. '/' .. require('humanlayer.state_paths').id())
    view().replace(entry, vim.split(model.text, '\n', { plain = true }), model.text ~= model.baseline[1].content)
    vim.bo[buffer].filetype = 'markdown'
    vim.cmd('belowright split'); vim.api.nvim_win_set_buf(0, buffer)
    view().setup(entry)
    return entry
  end
  if saved then return open(saved) end
  if #heads > 1 then vim.ui.select(heads, { prompt = 'Choose saved message edits', format_item = function(item) return item.id .. ' ' .. item.text:sub(1, 80) end }, function(record) if record then open(record) end end); return end
  return open(heads[1])
end
function M.write(entry, forced)
  local model = entry.model
  if model.outcome == 'pending' or model.outcome == 'unknown' then vim.notify('Check the saved operation outcome before writing again.', vim.log.levels.WARN); return end
  local current = find(view().snapshots[entry.sessionId] or {}, entry.messageId)
  local baseline = model.baseline[1]
  if not current or current.baseline ~= baseline.baseline then
    vim.notify('Could not save the queued message. It changed or left the queue. Your edits are saved; use :HumanLayerQueueCompare.', vim.log.levels.WARN); return
  end
  if model.text:match('^%s*$') then vim.notify('Enter message text before writing.', vim.log.levels.WARN); return end
  view().submit(entry, { sessionId = entry.sessionId, operationId = view().id(), delivery = forced and { type = 'interrupt', selectedId = entry.messageId, expected = baseline.baseline } or { type = 'normal' },
    changes = { { type = 'update', id = entry.messageId, expected = baseline.baseline, content = model.text } } })
end
function M.accept(entry, messages, unchanged)
  local current = find(messages, entry.messageId)
  entry.model.outcome = 'accepted'
  if not current then return end
  entry.model.baseline, entry.model.remote = { vim.deepcopy(current) }, messages
  if unchanged or (entry.submittedTick == nil and entry.model.text == entry.model.submitted.changes[1].content) then
    entry.model.text = current.content
    view().replace(entry, vim.split(current.content, '\n', { plain = true }), false)
  end
  for _, list in pairs(view().lists) do
    if list.sessionId == entry.sessionId and vim.deep_equal(list.draft.context, entry.draft.context) then
      view().persist(list)
      local before = vim.deepcopy(list.model.rows)
      list.model:acknowledge(current)
      if not vim.deep_equal(before, list.model.rows) then view().replace(list, list.model.rows, false) end
      view().persist(list)
    end
  end
end
function M.reload(entry)
  local current = find(view().snapshots[entry.sessionId] or {}, entry.messageId)
  if not current then vim.notify('This message is no longer queued. Your edits remain saved.', vim.log.levels.WARN); return end
  entry.model = edit.restore({ current }); entry.model.text, entry.model.messageId = current.content, entry.messageId
  view().replace(entry, vim.split(current.content, '\n', { plain = true }), false)
end
function M.remote(session, messages)
  for _, entry in pairs(M.entries) do
    if entry.sessionId == session and vim.deep_equal(entry.draft.context, require('humanlayer.store').context) then
      view().persist(entry)
      local current, baseline = find(messages, entry.messageId), entry.model.baseline[1]
      if current and entry.model.text == baseline.content and entry.model.outcome ~= 'unknown' and entry.model.outcome ~= 'pending' then
        entry.model.baseline, entry.model.text = { vim.deepcopy(current) }, current.content
        view().replace(entry, vim.split(current.content, '\n', { plain = true }), false)
      end
      view().refresh(entry)
    end
  end
end
return M
