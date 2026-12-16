local M = { lists = {}, followers = {}, snapshots = {}, stale = true }
local edit = require('humanlayer.queue_edit')
local drafts = require('humanlayer.drafts')
local paths = require('humanlayer.state_paths')
local function bridge() return require('humanlayer.bridge') end
local function store() return require('humanlayer.store') end
local function warn(message) vim.notify(message, vim.log.levels.WARN) end
function M.id()
  local random = paths.id()
  local time = string.format('%012x', os.time() * 1000 + math.floor(vim.uv.hrtime() % 1000000 / 1000))
  return time:sub(1, 8) .. '-' .. time:sub(9) .. '-7' .. random:sub(1, 3) .. '-8' .. random:sub(4, 6) .. '-' .. random:sub(7, 18)
end
function M.valid(entry)
  local follower = M.followers[entry.sessionId]
  return require('humanlayer.subscriptions').ready and follower and follower.subscription and not follower.stale and M.snapshots[entry.sessionId] and vim.deep_equal(entry.draft.context, store().context)
end
function M.persist(entry)
  if vim.api.nvim_buf_is_valid(entry.buffer) then
    if entry.messageId then entry.model.text = table.concat(vim.api.nvim_buf_get_lines(entry.buffer, 0, -1, false), '\n')
    else entry.model:apply(vim.api.nvim_buf_get_lines(entry.buffer, 0, -1, false)) end
  end
  entry.draft.queue = entry.model:snapshot()
  entry.draft.text = entry.model.text or table.concat(entry.model.rows, '\n')
  return drafts.save(entry.draft)
end
function M.refresh(entry)
  if not vim.api.nvim_buf_is_valid(entry.buffer) then return end
  local outcome = entry.model.outcome
  local label = outcome == 'unknown' and 'Write unconfirmed - use :HumanLayerQueueReconcile'
    or outcome == 'pending' and 'Saving queue'
    or outcome == 'rejected' and 'Not saved - compare your changes'
    or 'Local edits autosave; :w saves; :w! sends only the selected message'
  local delivery = entry.model.deliveryResult
  if outcome == 'accepted' and delivery then
    label = delivery.state == 'pending' and 'Changes saved; selected delivery pending - use :HumanLayerQueueReconcile'
      or delivery.state == 'delivered' and 'Changes saved; selected message delivered'
      or delivery.state == 'failed' and 'Changes saved; delivery failed - message not resent'
      or label
  end
  if not M.valid(entry) then label = 'Queue offline or account changed - edits retained' end
  for _, win in ipairs(vim.fn.win_findbuf(entry.buffer)) do
    vim.wo[win].winbar = (entry.messageId and 'Queued message' or 'Queue') .. ' | ' .. label
    if not entry.messageId then vim.wo[win].conceallevel, vim.wo[win].concealcursor = 2, 'nc' end
  end
end
function M.reconcile(entry)
  if not M.valid(entry) or not entry.model.submitted or (entry.model.outcome ~= 'unknown' and not (entry.model.deliveryResult and entry.model.deliveryResult.state == 'pending')) then return end
  bridge().request('queue.operation', { sessionId = entry.sessionId, operationId = entry.model.submitted.operationId }, function(err, result)
    if err or not result or not result.result or result.result == vim.NIL then
      warn('Could not confirm the queue write. Your changes are saved; a missing result does not mean the write failed.')
      return
    end
    M.accept(entry, result.result)
  end)
end
function M.accept(entry, result_outcome)
  if result_outcome then entry.model.deliveryResult = vim.deepcopy(result_outcome.delivery) end
  if not vim.deep_equal(entry.draft.context, store().context) then entry.model.outcome = 'unknown'; M.persist(entry); M.refresh(entry); return end
  bridge().request('queue.read', { sessionId = entry.sessionId }, function(err, result)
    if err or not result or not vim.deep_equal(entry.draft.context, store().context) then entry.model.outcome = 'unknown'; M.persist(entry); M.refresh(entry); return end
    M.persist(entry)
    local unchanged = vim.api.nvim_buf_is_valid(entry.buffer) and entry.submittedTick == vim.api.nvim_buf_get_changedtick(entry.buffer)
    if entry.messageId then
      require('humanlayer.queue_message').accept(entry, result.messages, unchanged)
    else
      local same_rows = vim.deep_equal(entry.model.rows, entry.model.submittedRows)
      entry.model:accept(result.messages)
      if same_rows then M.replace(entry, entry.model.rows, false) end
    end
    M.snapshots[entry.sessionId] = result.messages
    M.persist(entry); M.refresh(entry)
    local delivery = entry.model.deliveryResult or { state = 'none' }
    vim.notify(delivery.state == 'pending' and 'Queue changes saved. Only the selected message is waiting for delivery; use :HumanLayerQueueReconcile to check.'
      or delivery.state == 'delivered' and 'Queue changes saved. The selected message was delivered; other messages remain queued.'
      or delivery.state == 'failed' and ('Queue changes saved, but the selected message was not delivered. ' .. (delivery.reason or 'Check the session before sending again.'))
      or 'Queue changes saved. Messages remain queued for normal delivery.')
  end)
end
function M.submit(entry, input)
  local model = entry.model
  model.submitted, model.submittedRows, model.outcome = vim.deepcopy(input), vim.deepcopy(model.rows), 'pending'
  entry.submittedTick = vim.api.nvim_buf_get_changedtick(entry.buffer)
  if not M.persist(entry) then model.outcome = 'rejected'; return end
  M.refresh(entry)
  bridge().request('queue.write', input, function(err, result)
    if not err and result and result.kind == 'accepted' then M.accept(entry, result.result); return end
    model.outcome = not err and result and result.kind == 'rejected' and 'rejected' or 'unknown'
    M.persist(entry); M.refresh(entry)
    warn(model.outcome == 'unknown' and 'Could not confirm the queue write. Your edits are saved; use :HumanLayerQueueReconcile to check without resending.'
      or result and result.reason or 'Could not save the queue. Your edits are saved; compare the live queue before retrying.')
  end)
end
function M.write(entry, forced)
  if not M.persist(entry) then return end
  if entry.model.deliveryResult and entry.model.deliveryResult.state == 'pending' then warn('Check the selected delivery with :HumanLayerQueueReconcile before writing again. Your edits are saved.'); return end
  if not M.valid(entry) then warn('Could not save the queue. Check your connection and account; your edits are retained.'); return end
  if entry.messageId then require('humanlayer.queue_message').write(entry, forced); return end
  local input, message = entry.model:prepare(entry.sessionId, M.id(), M.id, forced and vim.api.nvim_win_get_cursor(0)[1] or nil)
  if not input then warn(message); return end
  M.submit(entry, input)
end
function M.replace(entry, rows, modified)
  entry.applying = true
  vim.api.nvim_buf_set_lines(entry.buffer, 0, -1, false, #rows > 0 and rows or { '' })
  vim.bo[entry.buffer].modified = modified
  entry.applying = false
end
function M.compare(entry)
  local remote = M.snapshots[entry.sessionId] or {}
  local rows = edit.rows(remote)
  if entry.messageId then
    rows = { 'Message no longer pending. Local edits are retained.' }
    for _, message in ipairs(remote) do if message.id == entry.messageId then rows = vim.split(message.content, '\n', { plain = true }) end end
  end
  vim.cmd('vertical new')
  local buffer = vim.api.nvim_get_current_buf()
  vim.bo[buffer].buftype, vim.bo[buffer].bufhidden, vim.bo[buffer].swapfile, vim.bo[buffer].modeline = 'nofile', 'wipe', false, false
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, rows)
  vim.bo[buffer].modifiable, vim.bo[buffer].modified = false, false
  vim.cmd('diffthis')
  for _, window in ipairs(vim.fn.win_findbuf(entry.buffer)) do vim.api.nvim_win_call(window, function() vim.cmd('diffthis') end) end
end
function M.setup(entry)
  local buffer = entry.buffer
  vim.b[buffer].humanlayer_queue_session = entry.sessionId
  vim.bo[buffer].buftype, vim.bo[buffer].bufhidden = 'acwrite', 'hide'
  vim.bo[buffer].swapfile, vim.bo[buffer].undofile, vim.bo[buffer].modeline = false, false, false
  vim.api.nvim_create_autocmd('BufWriteCmd', { buffer = buffer, callback = function() M.write(entry, vim.v.cmdbang == 1) end })
  vim.api.nvim_create_autocmd({ 'FileWriteCmd', 'FileAppendCmd' }, { buffer = buffer, callback = function() error('Use :w to save queue changes; alternate destinations are disabled.') end })
  vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerQueueReconcile', function() M.reconcile(entry) end, {})
  vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerQueueDrafts', function() M.recover(entry.sessionId) end, {})
  vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerQueueCompare', function() M.compare(entry) end, {})
  vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerQueueReload', function()
    if entry.model.outcome == 'unknown' or entry.model.outcome == 'pending' then warn('Check the saved operation outcome before reloading.'); return end
    M.persist(entry)
    vim.ui.select({ 'Keep local edits', 'Use live queue' }, { prompt = 'Replace these edits with the live queue? Saved revisions remain recoverable.' }, function(choice)
      if choice ~= 'Use live queue' then return end
      if entry.messageId then require('humanlayer.queue_message').reload(entry)
      else entry.model = edit.restore(M.snapshots[entry.sessionId] or {}); M.replace(entry, entry.model.rows, false) end
      M.persist(entry); M.refresh(entry)
    end)
  end, {})
  vim.api.nvim_buf_attach(buffer, false, { on_lines = function()
    if entry.applying then return end
    vim.schedule(function() if vim.api.nvim_buf_is_valid(buffer) then M.persist(entry); M.refresh(entry) end end)
  end })
  vim.api.nvim_create_autocmd({ 'BufLeave', 'TextChanged', 'TextChangedI' }, { buffer = buffer, callback = function() M.persist(entry) end })
  vim.api.nvim_create_autocmd('BufWipeout', { buffer = buffer, callback = function()
    M.persist(entry)
    if entry.messageId then require('humanlayer.queue_message').entries[entry.key] = nil else M.lists[entry.key] = nil end
    require('humanlayer.subscriptions').release('queue:' .. buffer)
    M.schedule()
  end })
  require('humanlayer.subscriptions').acquire('queue:' .. buffer)
  M.refresh(entry); M.schedule()
end
function M.open(session, record)
  session = session or vim.b.humanlayer_session or vim.b.humanlayer_queue_session
  if not session then warn('Open a session before browsing its queue.'); return end
  local context = store().context
  if not context then bridge().ensure(); warn('Connect your account before opening the queue.'); return end
  local key = paths.scope(context) .. ':' .. session
  if not record and M.lists[key] and vim.api.nvim_buf_is_valid(M.lists[key].buffer) then
    vim.cmd('belowright split'); vim.api.nvim_win_set_buf(0, M.lists[key].buffer); M.schedule(); return M.lists[key]
  end
  if not record then
    local heads = drafts.list(context, 'queue:' .. session)
    if #heads > 1 then vim.ui.select(heads, { prompt = 'Choose saved queue edits', format_item = function(item) return item.id .. ' ' .. item.text:sub(1, 80) end }, function(item) if item then M.open(session, item) end end); return end
    record = heads[1]
  end
  local draft = drafts.new(context, 'queue:' .. session, record)
  local model = edit.restore(M.snapshots[session] or {}, draft.queue)
  local buffer = vim.api.nvim_create_buf(true, false)
  if record then key = key .. ':' .. paths.id() end
  local entry = { key = key, sessionId = session, buffer = buffer, draft = draft, model = model }
  M.lists[key] = entry
  vim.api.nvim_buf_set_name(buffer, 'humanlayer://queue/' .. session .. '/' .. paths.id())
  M.replace(entry, model.rows, model:modified())
  vim.cmd('belowright split'); vim.api.nvim_win_set_buf(0, buffer)
  vim.cmd([[syntax match HumanLayerQueueIdentity /^\/hl:[0-9a-f-]\+\/ / conceal]])
  vim.keymap.set('n', '<CR>', function()
    M.persist(entry)
    local id = edit.identity(vim.api.nvim_get_current_line())
    if not id then warn('Select a queue message row.'); return end
    require('humanlayer.queue_message').open(entry, id)
  end, { buffer = buffer, desc = 'Edit queued message' })
  M.setup(entry)
  return entry
end
function M.recover(session)
  local context = store().context
  if not context or not session then return end
  local choices, ids = {}, {}
  for _, record in ipairs(drafts.list(context, 'queue:' .. session)) do
    choices[#choices + 1] = { record = record, label = 'Queue edits: ' .. record.id }
    for _, message in ipairs(record.queue.baseline) do ids[message.id] = true end
    for id in pairs(record.queue.editors or {}) do ids[id] = true end
  end
  for id in pairs(ids) do
    for _, record in ipairs(drafts.list(context, 'queue-message:' .. session .. ':' .. id)) do
      choices[#choices + 1] = { record = record, messageId = id, label = 'Message edits: ' .. record.text:sub(1, 80) }
    end
  end
  vim.ui.select(choices, { prompt = 'Choose saved queue work', format_item = function(item) return item.label end }, function(choice)
    if not choice then return end
    local list = M.open(session, choice.messageId and nil or choice.record)
    if list and choice.messageId then require('humanlayer.queue_message').open(list, choice.messageId, choice.record) end
  end)
end
function M.event(event)
  local follower = M.followers[event.sessionId]
  if not follower or not follower.subscription or event.subscriptionId ~= follower.subscription.subscriptionId or event.generation ~= follower.subscription.generation or event.seq <= follower.seq then return end
  if event.seq ~= follower.seq + 1 then follower.subscription = nil; M.schedule(); return end
  follower.seq = event.seq
  follower.stale = event.stale == true
  M.stale = follower.stale
  if event.messages then
    M.snapshots[event.sessionId] = event.messages
    for _, entry in pairs(M.lists) do
      if entry.sessionId == event.sessionId and vim.deep_equal(entry.draft.context, store().context) then
        M.persist(entry); local before = vim.deepcopy(entry.model.rows)
        entry.model:reconcile(event.messages)
        if not vim.deep_equal(before, entry.model.rows) then M.replace(entry, entry.model.rows, false) end
        M.persist(entry); M.refresh(entry)
      end
    end
    require('humanlayer.queue_message').remote(event.sessionId, event.messages)
  end
end
function M.visibility()
  local displayed = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local id = vim.b[vim.api.nvim_win_get_buf(win)].humanlayer_queue_session
    if id then displayed[id] = true end
  end
  for id in pairs(M.followers) do
    if not displayed[id] then
      M.followers[id] = nil
      if require('humanlayer.subscriptions').ready then bridge().request('queue.close', { sessionId = id }, function() end) end
    end
  end
  for id in pairs(displayed) do
    local follower = M.followers[id] or { seq = 0 }; M.followers[id] = follower
    if require('humanlayer.subscriptions').ready and not follower.subscription and not follower.pending then
      follower.pending = true
      bridge().request('queue.open', { sessionId = id }, function(err, result)
        if M.followers[id] ~= follower then return end
        follower.pending = false
        if not err then follower.subscription, follower.seq = result, 0 end
      end)
    end
  end
end
function M.schedule()
  if M.scheduled then return end; M.scheduled = true
  vim.schedule(function() M.scheduled = false; M.visibility() end)
end
function M.disconnected() M.followers, M.stale = {}, true end
function M.connected()
  if not vim.deep_equal(M.context, store().context) then M.snapshots = {}; M.context = vim.deepcopy(store().context) end
  M.schedule()
end
vim.api.nvim_create_autocmd({ 'BufWinEnter', 'BufWinLeave', 'BufEnter', 'WinClosed', 'TabEnter', 'TabClosed' }, { callback = M.schedule })
vim.api.nvim_create_autocmd('VimLeavePre', { callback = function()
  for _, entry in pairs(M.lists) do M.persist(entry) end
  for _, entry in pairs(require('humanlayer.queue_message').entries) do M.persist(entry) end
end })
return M
