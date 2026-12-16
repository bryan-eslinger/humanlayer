local M = { entries = {}, unsaved = {} }
local drafts = require('humanlayer.drafts')
local function text(buf) return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n') end
local function label(buf)
  local entry = M.entries[buf]
  if not entry then return end
  local recipient = entry.draft.feedback
  local outcome = entry.draft.outcome
  local status = outcome == 'unknown' and 'Send unconfirmed; inspect history and queue' or outcome == 'pending' and 'Sending' or outcome == 'rejected' and 'Not sent; text retained' or 'Threads stay open'
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    vim.wo[win].winbar = ('Feedback to ' .. recipient.name .. ' (' .. recipient.sessionId .. ') | :w queues; :w! interrupts | ' .. status):gsub('[\r\n]', ' '):gsub('%%', '%%%%')
  end
end
function M.persist(buf)
  local entry = M.entries[buf]
  if not entry then return end
  if vim.api.nvim_buf_is_valid(buf) then entry.draft.text = text(buf) end
  return drafts.save(entry.draft)
end
function M.send(buf, mode)
  local entry, store = M.entries[buf], require('humanlayer.store')
  if not entry or entry.pending then return end
  if store.state ~= 'ready' or store.stale or not vim.deep_equal(entry.draft.context, store.context) then
    vim.notify('Could not send feedback. Reconnect the draft\'s account and refresh before sending.', vim.log.levels.WARN); return
  end
  if entry.draft.submitted then
    vim.notify('Could not confirm the earlier feedback send. Your text is saved; inspect the recipient\'s history and queue before collecting another batch.', vim.log.levels.WARN); return
  end
  local submitted, tick, version = text(buf), vim.api.nvim_buf_get_changedtick(buf), entry.version
  if not submitted:find('%S') then return end
  local previous = entry.draft.outcome
  entry.draft.text, entry.draft.submitted, entry.draft.outcome = submitted, submitted, 'pending'
  entry.draft.submission = { id = require('humanlayer.state_paths').id(), mode = mode, revision = entry.draft.parent }
  if not drafts.save(entry.draft) then
    entry.draft.submitted, entry.draft.submission, entry.draft.outcome = nil, nil, previous
    return
  end
  entry.pending = true
  label(buf)
  local recipient = entry.draft.feedback
  require('humanlayer.bridge').request('review.sendFeedback', { taskId = recipient.taskId, sessionId = recipient.sessionId, text = submitted, mode = mode }, function(err, result)
    entry.pending = false
    local outcome = not err and result and result.outcome or 'unknown'
    if outcome ~= 'queued' and outcome ~= 'continued' and outcome ~= 'rejected' then outcome = 'unknown' end
    entry.draft.outcome = outcome
    local valid = vim.api.nvim_buf_is_valid(buf)
    local current = valid and text(buf) or entry.draft.text
    entry.draft.text = current
    if outcome ~= 'unknown' then entry.draft.submitted, entry.draft.submission = nil, nil end
    if (outcome == 'queued' or outcome == 'continued') and current == submitted and entry.version == version and (not valid or vim.api.nvim_buf_get_changedtick(buf) == tick) then
      entry.draft.text = ''
      if valid then vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '' }); vim.bo[buf].modified = false end
    end
    drafts.save(entry.draft)
    if valid then vim.b[buf].humanlayer_delivery_outcome = outcome; label(buf) end
    local message = (outcome == 'queued' or outcome == 'continued') and 'Feedback sent. Threads stay open; resolve them separately after verification.'
      or outcome == 'rejected' and 'Could not send feedback. Your text is saved; check recipient access before writing again.'
      or 'Could not confirm feedback delivery. Your text is saved; inspect the recipient\'s history and queue.'
    vim.notify(message, vim.log.levels.INFO)
  end)
end
function M.open(taskId, record)
  local context = require('humanlayer.store').context
  if not context then return end
  if record.context then
    if not vim.deep_equal(context, record.context) then return end
    record = vim.tbl_extend('force', {}, record, { id = record.parent })
  end
  if record.id then
    for buf, entry in pairs(M.entries) do
      if entry.draft.parent == record.id and vim.deep_equal(context, entry.draft.context) and vim.api.nvim_buf_is_valid(buf) then require('humanlayer.views').content(buf); return buf end
    end
  end
  local draft = drafts.new(context, 'feedback:' .. taskId, record)
  if draft.outcome == 'pending' then draft.outcome = 'unknown' end
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(buf, 'humanlayer://feedback/' .. taskId .. '/' .. draft.draftId .. '/' .. require('humanlayer.state_paths').id())
  vim.bo[buf].buftype, vim.bo[buf].bufhidden, vim.bo[buf].filetype = 'acwrite', 'hide', 'markdown'
  vim.bo[buf].swapfile, vim.bo[buf].undofile, vim.bo[buf].modeline = false, false, false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(draft.text, '\n', { plain = true }))
  M.entries[buf] = { draft = draft, version = 0 }
  require('humanlayer.subscriptions').acquire('feedback:' .. buf)
  vim.api.nvim_buf_attach(buf, false, { on_lines = function()
    if M.entries[buf] then M.entries[buf].version = M.entries[buf].version + 1 end
    vim.schedule(function() if M.entries[buf] then M.persist(buf) end end)
  end })
  vim.api.nvim_create_autocmd({ 'BufLeave', 'TextChanged', 'TextChangedI' }, { buffer = buf, callback = function() M.persist(buf) end })
  vim.api.nvim_create_autocmd('BufWriteCmd', { buffer = buf, callback = function(event)
    if event.match ~= vim.api.nvim_buf_get_name(buf) then error('Use :write to send feedback; alternate destinations are disabled.') end
    M.send(buf, vim.v.cmdbang == 1 and 'interrupt' or 'normal')
  end })
  vim.api.nvim_create_autocmd({ 'FileWriteCmd', 'FileAppendCmd' }, { buffer = buf, callback = function() error('Use :write to send feedback; alternate destinations are disabled.') end })
  vim.api.nvim_create_autocmd('BufWinEnter', { buffer = buf, callback = function() label(buf) end })
  vim.api.nvim_create_autocmd('BufWinLeave', { buffer = buf, callback = function() vim.wo.winbar = '' end })
  vim.api.nvim_create_autocmd('BufWipeout', { buffer = buf, once = true, callback = function()
    if not M.persist(buf) then M.unsaved[buf] = draft end
    require('humanlayer.subscriptions').release('feedback:' .. buf)
    M.entries[buf] = nil
  end })
  vim.api.nvim_buf_create_user_command(buf, 'HumanLayerReviewConfirm', function() M.send(buf, 'normal') end, {})
  vim.api.nvim_buf_create_user_command(buf, 'HumanLayerReview', function() require('humanlayer.review').open(taskId) end, {})
  vim.api.nvim_buf_create_user_command(buf, 'HumanLayerFeedbackContext', function()
    vim.notify('Recipient: ' .. draft.feedback.name .. ' (' .. draft.feedback.sessionId .. ')\nCollected threads: ' .. table.concat(draft.feedback.threadIds, ', ') .. '\nSending does not resolve threads.')
  end, {})
  require('humanlayer.views').content(buf)
  label(buf)
  M.persist(buf)
  return buf
end
function M.recover(taskId)
  local rows = {}
  for _, row in ipairs(require('humanlayer.pickers.collections').drafts()) do if row.scope == 'feedback:' .. taskId then rows[#rows + 1] = row end end
  for _, draft in pairs(M.unsaved) do if draft.feedback.taskId == taskId and vim.deep_equal(draft.context, require('humanlayer.store').context) then
    rows[#rows + 1] = { value = draft.draftId, display = 'Unsaved feedback', ordinal = draft.text, preview = { draft.text }, record = draft }
  end end
  require('humanlayer.pickers.common').open({ title = 'Recover feedback', local_only = true, entries = function() return rows end, select = function(row)
    if row.issue then require('humanlayer.pickers.collections').restore(row) else M.open(taskId, row.record) end
  end })
end
vim.api.nvim_create_autocmd('VimLeavePre', { callback = function() for buf in pairs(M.entries) do M.persist(buf) end end })
return M
