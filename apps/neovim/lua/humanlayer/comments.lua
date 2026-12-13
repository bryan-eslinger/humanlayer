local M = { entries = {}, unsaved = {} }
local drafts = require('humanlayer.drafts')
local function contents(buf) return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n') end
local function ready(entry)
  local store = require('humanlayer.store')
  return store.state == 'ready' and vim.deep_equal(store.context, entry.draft.context)
end
function M.persist(buf)
  local entry = M.entries[buf]
  if not entry then return end
  local current = contents(buf)
  if entry.published_text == current then return true end
  entry.draft.text = current
  return drafts.save(entry.draft)
end
function M.save(buf, reconcile)
  local entry = M.entries[buf]
  if not entry or entry.pending then return end
  if not ready(entry) then vim.notify('Reconnect the comment\'s account before publishing.', vim.log.levels.WARN); return end
  if entry.draft.outcome == 'saved' then vim.notify('This comment is published. Newer edits remain local; start a new comment or reply to publish them.'); return end
  if entry.draft.submitted and not reconcile then
    vim.notify('Could not confirm this comment was saved. Run :HumanLayerCommentReconcile; do not publish a duplicate.', vim.log.levels.WARN); return
  end
  local submitted = reconcile and entry.draft.submitted or contents(buf)
  if not submitted or not submitted:find('%S') then return end
  local previous = { entry.draft.submitted, entry.draft.outcome }
  if not reconcile then entry.draft.submitted, entry.draft.outcome = submitted, 'pending' end
  if not M.persist(buf) then entry.draft.submitted, entry.draft.outcome = previous[1], previous[2]; return end
  entry.pending = true
  require('humanlayer.bridge').request(reconcile and 'review.reconcile' or 'review.saveComment', { draft = entry.draft.review, text = submitted }, function(err, result)
    entry.pending = false
    local outcome = err and 'unknown' or (result and result.outcome or 'unknown')
    entry.draft.outcome = outcome == 'pending' and 'unknown' or outcome
    if outcome == 'saved' then
      entry.draft.submitted = nil
      if vim.api.nvim_buf_is_valid(buf) and contents(buf) == submitted then
        entry.published_text, entry.draft.text = submitted, ''
        vim.bo[buf].modified = false
      end
      vim.notify('Comment published. The thread stays open; no feedback was sent.')
    else vim.notify('Could not confirm the comment was saved. Your draft and captured code are retained; reconcile before retrying.', vim.log.levels.WARN) end
    drafts.save(entry.draft)
  end)
end
function M.edit(metadata, record)
  local context = require('humanlayer.store').context
  if not context then return end
  local draft = drafts.new(context, 'review:' .. metadata.taskId, record)
  draft.review = vim.deepcopy(metadata)
  if draft.outcome == 'pending' then draft.outcome = 'unknown' end
  if not drafts.save(draft) then return end
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(buf, 'humanlayer://comment/' .. metadata.id .. '/' .. draft.draftId)
  vim.bo[buf].buftype, vim.bo[buf].bufhidden = 'acwrite', 'hide'
  vim.bo[buf].swapfile, vim.bo[buf].undofile, vim.bo[buf].modeline = false, false, false
  vim.bo[buf].filetype = 'markdown'
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(draft.text, '\n', { plain = true }))
  M.entries[buf] = { draft = draft }
  vim.b[buf].humanlayer_review_draft = metadata
  vim.api.nvim_buf_attach(buf, false, { on_lines = function() vim.schedule(function() if M.entries[buf] and vim.api.nvim_buf_is_valid(buf) then M.persist(buf) end end) end })
  vim.api.nvim_create_autocmd({ 'BufLeave', 'TextChanged', 'TextChangedI' }, { buffer = buf, callback = function() M.persist(buf) end })
  vim.api.nvim_create_autocmd('BufWriteCmd', { buffer = buf, callback = function() M.save(buf) end })
  vim.api.nvim_create_autocmd({ 'FileWriteCmd', 'FileAppendCmd' }, { buffer = buf, callback = function() error('Use :write to publish this comment; alternate destinations are disabled.') end })
  vim.api.nvim_create_autocmd('BufWipeout', { buffer = buf, once = true, callback = function()
    if not M.persist(buf) then M.unsaved[draft.draftId] = draft end
    M.entries[buf] = nil
  end })
  vim.api.nvim_buf_create_user_command(buf, 'HumanLayerCommentReconcile', function() M.save(buf, true) end, {})
  vim.api.nvim_buf_create_user_command(buf, 'HumanLayerCommentContext', function() M.context(buf) end, {})
  require('humanlayer.review').bind(buf, metadata.taskId)
  vim.cmd('botright split')
  vim.api.nvim_win_set_buf(0, buf)
  vim.wo.winbar = 'Comment on captured content | :write publishes; no agent message'
  if metadata.handle then vim.notify(metadata.location .. '. Captured context is frozen; :HumanLayerCommentContext opens retained code.') end
  return buf
end
function M.open(view, buf, first, last)
  local comparison = require('humanlayer.diff').loaded(view)
  if not comparison then vim.notify('Reload both unchanged review buffers before commenting.', vim.log.levels.WARN); return end
  local context, epoch = vim.deepcopy(require('humanlayer.store').context), require('humanlayer.subscriptions').epoch
  require('humanlayer.bridge').request('review.freeze', { handle = comparison.handle, side = vim.b[buf].humanlayer_side, start = first, ['end'] = last }, function(err, metadata)
    if err or epoch ~= require('humanlayer.subscriptions').epoch or not vim.deep_equal(context, require('humanlayer.store').context) then
      vim.notify('Could not capture this comment. Reconnect and select the loaded code again.', vim.log.levels.WARN); return
    end
    M.edit(metadata)
  end)
end
function M.restore(taskId)
  local store = require('humanlayer.store')
  local records = drafts.list(store.context, 'review:' .. taskId)
  for _, draft in pairs(M.unsaved) do if draft.review.taskId == taskId and vim.deep_equal(draft.context, store.context) then table.insert(records, { id = draft.parent, draftId = draft.draftId, review = draft.review, text = draft.text, outcome = draft.outcome, submitted = draft.submitted }) end end
  vim.ui.select(records, { prompt = 'Restore a comment draft; nothing publishes automatically', format_item = function(record) return (record.review and record.review.location or 'Invalid draft') .. ' - ' .. record.text:sub(1, 60) end }, function(record)
    if record and type(record.review) == 'table' then
      for buf, entry in pairs(M.entries) do if entry.draft.draftId == record.draftId and vim.deep_equal(entry.draft.context, store.context) then require('humanlayer.views').content(buf); return end end
      M.edit(record.review, record)
    end
  end)
end
function M.context(buf)
  local entry = M.entries[buf]
  if not entry or not (entry.draft.review.handle or entry.draft.review.artifactHandle) or not ready(entry) then return end
  local epoch = require('humanlayer.subscriptions').epoch
  require('humanlayer.bridge').request('review.restore', { draft = entry.draft.review }, function(err, result)
    if err or epoch ~= require('humanlayer.subscriptions').epoch then vim.notify('Could not open retained code. Keep the draft and inspect private snapshot storage.', vim.log.levels.WARN); return end
    if entry.draft.review.artifactId then require('humanlayer.artifacts').retained(result)
    else require('humanlayer.diff').retained(result, entry.draft.review.id) end
  end)
end
vim.api.nvim_create_autocmd('VimLeavePre', { callback = function() for buf in pairs(M.entries) do M.persist(buf) end end })
return M
