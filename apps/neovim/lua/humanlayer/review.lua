local M = { interests = {}, previews = {}, uncertain = {}, buffers = {} }
local function store() return require('humanlayer.store') end
local function warn(err)
  local message = 'Could not complete the review action. Reconnect and inspect saved threads before retrying.'
  if type(err) == 'table' and err.code == -32004 and type(err.message) == 'string' then message = message .. '\n' .. err.message end
  vim.notify(message, vim.log.levels.WARN)
end
function M.subscribe(id)
  local entry = M.interests[id]
  if not entry or entry.pending or entry.active or not require('humanlayer.subscriptions').ready then return end
  entry.pending = true
  local epoch = require('humanlayer.subscriptions').epoch
  require('humanlayer.bridge').request('review.subscribe', { taskId = id }, function(err, result)
    if epoch ~= require('humanlayer.subscriptions').epoch or M.interests[id] ~= entry then return end
    entry.pending = false
    if err then warn(); return end
    entry.active = true
    store().reviews[id] = { subscription = result, seq = 0, entities = {}, stale = true }
  end)
end
function M.connected() for id in pairs(M.interests) do M.subscribe(id) end end
function M.disconnected()
  for id, entry in pairs(M.interests) do
    entry.active, entry.pending = false, false
    if store().reviews[id] then store().reviews[id].stale, store().reviews[id].subscription = true, nil end
  end
  for _, entry in pairs(M.previews) do if entry.state == 'prepared' then entry.state = 'expired' end end
end
function M.event(event)
  local detail = store().reviews[event.taskId]
  local active = detail and detail.subscription
  if not active or active.subscriptionId ~= event.subscriptionId or active.generation ~= event.generation or event.seq <= detail.seq then return end
  if event.seq ~= detail.seq + 1 then
    detail.stale = true
    if M.interests[event.taskId] then M.interests[event.taskId].active = false; M.subscribe(event.taskId) end
  else
    detail.seq = event.seq
    if event.kind == 'snapshot' then detail.entities, detail.stale = event.entities, false else detail.stale = true end
  end
  store().changed()
end
function M.bind(buf, taskId)
  local entry = M.interests[taskId] or { buffers = {} }
  M.interests[taskId] = entry
  entry.buffers[buf] = true
  require('humanlayer.subscriptions').acquire('review:' .. buf)
  M.subscribe(taskId)
  vim.api.nvim_create_autocmd('BufWipeout', { buffer = buf, once = true, callback = function()
    vim.schedule(function()
    entry.buffers[buf] = nil
    require('humanlayer.subscriptions').release('review:' .. buf)
    if not next(entry.buffers) and M.interests[taskId] == entry then
      M.interests[taskId] = nil
      if require('humanlayer.subscriptions').ready then require('humanlayer.bridge').request('review.close', { taskId = taskId }, function() end) end
      store().reviews[taskId] = nil
    end
    end)
  end })
  vim.api.nvim_buf_create_user_command(buf, 'HumanLayerReview', function() M.open(taskId) end, {})
  vim.api.nvim_buf_create_user_command(buf, 'HumanLayerReviewSend', function() M.prepare(taskId) end, {})
  vim.api.nvim_buf_create_user_command(buf, 'HumanLayerReviewDrafts', function() require('humanlayer.comments').restore(taskId) end, {})
end
function M.prepare(taskId)
  if store().state ~= 'ready' then warn(); return end
  local context, epoch = vim.deepcopy(store().context), require('humanlayer.subscriptions').epoch
  require('humanlayer.bridge').request('review.prepareDelivery', { taskId = taskId }, function(err, preview)
    if err or epoch ~= require('humanlayer.subscriptions').epoch or not vim.deep_equal(context, store().context) then warn(err); return end
    local buf = require('humanlayer.views').buffer('humanlayer://review-preview/' .. preview.preparationId)
    local lines = { 'Send feedback to ' .. preview.recipient.name:gsub('[\r\n]', ' ') .. ' (' .. preview.recipient.id .. ')', 'Included threads: ' .. table.concat(preview.threadIds, ', '), 'Threads stay open. Busy sessions queue feedback. This exact text will be sent:', '' }
    vim.list_extend(lines, vim.split(preview.text, '\n', { plain = true }))
    require('humanlayer.views').write(buf, lines)
    local entry = { preview = preview, context = context, state = 'prepared' }
    M.previews[buf] = entry
    vim.api.nvim_buf_create_user_command(buf, 'HumanLayerReviewConfirm', function() M.confirm(buf) end, {})
    require('humanlayer.views').content(buf)
    vim.notify('Inspect the exact recipient and feedback, then :HumanLayerReviewConfirm. Close the preview to cancel.')
  end)
end
function M.confirm(buf)
  local entry = M.previews[buf]
  if not entry or entry.state ~= 'prepared' or store().state ~= 'ready' or not vim.deep_equal(entry.context, store().context) then warn(); return end
  entry.state = 'pending'
  require('humanlayer.bridge').request('review.sendPrepared', { preparationId = entry.preview.preparationId }, function(err, result)
    entry.state = err and 'unknown' or (result and result.outcome or 'unknown')
    if vim.api.nvim_buf_is_valid(buf) then vim.b[buf].humanlayer_delivery_outcome = entry.state end
    if entry.state == 'queued' or entry.state == 'continued' then vim.notify('Feedback sent. Threads stay open; resolve them separately after verification.')
    elseif entry.state == 'unknown' then vim.notify('Could not confirm feedback delivery. Inspect the conversation and queued messages before explicitly preparing another batch.', vim.log.levels.WARN)
    else vim.notify('Could not deliver this batch. Inspect session access and prepare a new preview.', vim.log.levels.WARN) end
  end)
end
function M.resolve(taskId, thread, resolved)
  local key = require('humanlayer.state_paths').scope(store().context) .. ':' .. thread.id
  if M.uncertain[key] or store().state ~= 'ready' then warn(); return end
  M.uncertain[key] = true
  if resolved == nil then resolved = not thread.resolved end
  require('humanlayer.bridge').request('review.resolve', { taskId = taskId, commentId = thread.id, resolved = resolved }, function(err, result)
    if not err and result.outcome == 'saved' then M.uncertain[key] = nil else warn() end
  end)
end
function M.open_thread(taskId, id)
  local buf = M.open(taskId)
  if not buf then return end
  for row, thread in pairs(vim.b[buf].humanlayer_thread_rows or {}) do
    if type(thread) == 'table' and thread.id == id then vim.api.nvim_win_set_cursor(0, { row, 0 }); return buf end
  end
  vim.notify('This thread is no longer available. Refresh the review.', vim.log.levels.WARN)
end
function M.open(taskId)
  if not taskId then
    vim.ui.select(store().tasks(), { prompt = 'Choose a task review', format_item = function(row) return row.task.name end }, function(row) if row then M.open(row.task.id) end end)
    return
  end
  local key = require('humanlayer.state_paths').scope(store().context) .. ':' .. taskId
  local buf = M.buffers[key]
  if buf and vim.api.nvim_buf_is_valid(buf) then require('humanlayer.views').content(buf); return buf end
  buf = require('humanlayer.views').buffer('humanlayer://review/' .. key)
  M.buffers[key] = buf
  if not vim.b[buf].humanlayer_review_bound then
    vim.b[buf].humanlayer_review_bound = true
    M.bind(buf, taskId)
    local function render()
      if not vim.api.nvim_buf_is_valid(buf) then return end
      local detail = store().reviews[taskId]
      local lines = { 'Task review comments', detail and not detail.stale and 'Saved threads; sending does not resolve' or 'Comments unavailable or stale; reconnect to refresh', ':HumanLayerReviewSend | :HumanLayerReviewDrafts', '' }
      local rows = {}
      for _, thread in ipairs(detail and detail.entities or {}) do
        table.insert(lines, (thread.resolved and '[Resolved] ' or '[Open] ') .. thread.location:gsub('[\r\n]', ' ') .. ' - ' .. thread.id)
        rows[#lines] = thread
        table.insert(lines, thread.context)
        for _, line in ipairs(vim.split(thread.excerpt .. '\n' .. thread.text, '\n', { plain = true })) do table.insert(lines, '  ' .. line) end
        for _, reply in ipairs(thread.replies) do
          table.insert(lines, '  Reply:')
          for _, line in ipairs(vim.split(reply.text, '\n', { plain = true })) do table.insert(lines, '    ' .. line) end
        end
        table.insert(lines, '')
      end
      vim.b[buf].humanlayer_thread_rows = rows
      require('humanlayer.views').write(buf, lines)
    end
    local unwatch = store().watch(render)
    vim.api.nvim_create_autocmd('BufWipeout', { buffer = buf, once = true, callback = unwatch })
    local function selected(action)
      local thread = (vim.b[buf].humanlayer_thread_rows or {})[vim.api.nvim_win_get_cursor(0)[1]]
      if type(thread) == 'table' and store().reviews[taskId] and not store().reviews[taskId].stale then action(thread) end
    end
    vim.api.nvim_buf_create_user_command(buf, 'HumanLayerThreadResolve', function() selected(function(thread) M.resolve(taskId, thread, true) end) end, {})
    vim.api.nvim_buf_create_user_command(buf, 'HumanLayerThreadReopen', function() selected(function(thread) M.resolve(taskId, thread, false) end) end, {})
    vim.api.nvim_buf_create_user_command(buf, 'HumanLayerThreadReply', function() selected(function(thread)
      local epoch = require('humanlayer.subscriptions').epoch
      require('humanlayer.bridge').request('review.beginReply', { taskId = taskId, rootId = thread.id }, function(err, metadata)
        if err or epoch ~= require('humanlayer.subscriptions').epoch then warn(); return end
        require('humanlayer.comments').edit(metadata)
      end)
    end) end, {})
    render()
  end
  require('humanlayer.views').content(buf)
  return buf
end
return M
