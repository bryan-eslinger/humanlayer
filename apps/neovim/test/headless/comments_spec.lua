local store, subscriptions = require('humanlayer.store'), require('humanlayer.subscriptions')
local comments, review, diff = require('humanlayer.comments'), require('humanlayer.review'), require('humanlayer.diff')
local original = package.loaded['humanlayer.bridge']
store.state, store.stale = 'ready', false
store.context = { accountId = 'review-user', organizationId = 'review-org', environment = 'test', apiOrigin = 'http://localhost:1', syncOrigin = 'http://localhost:2' }
subscriptions.ready = true
local calls, save_callback, freeze_callback = {}, nil, nil
local serial = 0
package.loaded['humanlayer.bridge'] = { ensure = function() end, request = function(method, input, callback)
  table.insert(calls, { method = method, input = vim.deepcopy(input) })
  if method == 'review.freeze' then freeze_callback = function()
    serial = serial + 1
    callback(nil, { id = 'draft-' .. serial, taskId = 'task-comments', handle = input.handle, side = input.side, start = input.start, ['end'] = input['end'], location = 'repo: code.lua (old 1-2)', excerpt = '-exact captured code' })
  end
  elseif method == 'review.saveComment' then save_callback = callback
  elseif method == 'review.reconcile' then callback(nil, { outcome = 'saved' })
  elseif method == 'review.subscribe' then callback(nil, { subscriptionId = 'comments', generation = 'gen' })
  elseif method == 'review.prepareDelivery' then serial = serial + 1; callback(nil, { preparationId = 'prepared-' .. serial, taskId = input.taskId, recipient = { id = 'fixed-session', name = 'Fixed recipient' }, text = '<diff_comments>Exact immutable feedback</diff_comments>', threadIds = { 'root' } })
  elseif method == 'review.sendFeedback' then save_callback = callback
  else callback(nil, {}) end
end }
local loaded = diff.loaded
local comparison = { handle = 'loaded-old', taskId = 'task-comments', path = 'code.lua' }
diff.loaded = function() return comparison end
local source = vim.api.nvim_create_buf(false, true)
vim.b[source].humanlayer_side = 'old'
comments.open({}, source, 1, 2)
comparison = { handle = 'newer-while-capturing', taskId = 'task-comments', path = 'code.lua' }
freeze_callback()
local buf = vim.api.nvim_get_current_buf()
local entry = comments.entries[buf]
assert(entry.draft.review.handle == 'loaded-old', 'Opening freezes the exact loaded snapshot before asynchronous editing')
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'Exact comment', '', 'with indentation' })
assert(comments.persist(buf))
assert(not vim.bo[buf].swapfile and not vim.bo[buf].undofile and not vim.bo[buf].modeline)
local save = require('humanlayer.drafts').save
require('humanlayer.drafts').save = function() return nil end
local failed_count = #calls
vim.cmd('write')
assert(#calls == failed_count and not entry.pending, 'A failed durable save prevents publication')
require('humanlayer.drafts').save = save
vim.cmd('write')
assert(calls[#calls].method == 'review.saveComment' and calls[#calls].input.draft.handle == 'loaded-old')
local count = #calls
vim.cmd('write')
assert(#calls == count, 'In-flight duplicate saves are blocked')
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'Newer local edits during save' })
save_callback(nil, { outcome = 'saved' })
assert(vim.api.nvim_buf_get_lines(buf, 0, -1, false)[1] == 'Newer local edits during save')
assert(comments.persist(buf))
assert(require('humanlayer.drafts').list(store.context, 'review:task-comments')[1].text == 'Newer local edits during save')
-- A declined reload or local modification cannot manufacture a newer usable anchor.
diff.loaded = function() return nil end
count = #calls
comments.open({}, source, 1, 1)
assert(#calls == count)
diff.loaded = loaded
local unknown = comments.edit({ id = 'unknown-draft', taskId = 'task-comments', rootId = 'root', location = 'Reply' })
vim.api.nvim_buf_set_lines(unknown, 0, -1, false, { 'Keep exact unknown save' })
vim.cmd('write')
save_callback({ code = -32000 })
assert(comments.entries[unknown].draft.outcome == 'unknown')
count = #calls
vim.cmd('write')
assert(#calls == count, 'Unknown saves do not replay')
vim.cmd('HumanLayerCommentReconcile')
assert(comments.entries[unknown].draft.outcome == 'saved')
review.prepare('task-comments')
local previewbuf = vim.api.nvim_get_current_buf()
assert(vim.wo.winbar:find('fixed-session', 1, true))
assert(vim.bo[previewbuf].modifiable)
local feedback = require('humanlayer.feedback')
assert(feedback.entries[previewbuf].draft.feedback.threadIds[1] == 'root')
vim.cmd('write')
vim.cmd('write')
assert(calls[#calls].input.mode == 'normal' and calls[#calls].input.sessionId == 'fixed-session')
vim.api.nvim_buf_set_lines(previewbuf, 0, -1, false, { 'Newer feedback while sending' })
save_callback(nil, { outcome = 'queued' })
assert(feedback.entries[previewbuf].draft.text == 'Newer feedback while sending')
vim.cmd('write!')
assert(calls[#calls].input.mode == 'interrupt')
save_callback(nil, { outcome = 'continued' })
assert(feedback.entries[previewbuf].draft.text == '')
local sends = 0
for _, call in ipairs(calls) do if call.method == 'review.sendFeedback' then sends = sends + 1 end; assert(call.method ~= 'review.resolve') end
assert(sends == 2)
review.event({ taskId = 'task-comments', subscriptionId = 'comments', generation = 'obsolete', seq = 1, kind = 'snapshot', entities = { { id = 'wrong' } } })
assert(#store.reviews['task-comments'].entities == 0)
review.event({ taskId = 'task-comments', subscriptionId = 'comments', generation = 'gen', seq = 1, kind = 'snapshot', entities = {} })
assert(not store.reviews['task-comments'].stale)
review.prepare('task-comments')
local expired = vim.api.nvim_get_current_buf()
review.disconnected()
vim.cmd('write!')
save_callback({ code = -32000 })
local saved = require('humanlayer.drafts').list(store.context, 'feedback:task-comments')[1]
assert(saved.outcome == 'unknown' and saved.submission.mode == 'interrupt')
count = #calls
vim.cmd('write')
assert(#calls == count, 'Unknown feedback never replays')
local restored = feedback.open('task-comments', saved)
assert(feedback.entries[restored].draft.outcome == 'unknown' and #calls == count)
vim.cmd('write!')
assert(#calls == count, 'Feedback restores independently without replay')
local old_context = vim.deepcopy(store.context)
store.context.accountId = 'different-user'
count = #calls
comments.save(buf)
assert(#calls == count, 'Cross-account drafts cannot publish')
store.context = old_context
for _, buffer in ipairs({ buf, unknown }) do vim.api.nvim_buf_delete(buffer, { force = true }) end
package.loaded['humanlayer.bridge'] = original
