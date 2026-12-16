require('humanlayer.config').setup({ node = vim.env.HUMANLAYER_TEST_NODE, bridge = vim.env.HUMANLAYER_TEST_RUNTIME .. '/dist/test-bridge.js' })
local store, bridge = require('humanlayer.store'), require('humanlayer.bridge')
local comments = require('humanlayer.comments')
require('humanlayer.tree').open()
assert(vim.wait(5000, function() return not store.stale end))
local select = vim.ui.select
vim.ui.select = function(items, _, callback)
  for _, item in ipairs(items) do if item.text:find('Restore exact captured draft', 1, true) then callback(item); return end end
  error('Saved review draft not found')
end
comments.restore('task')
vim.ui.select = select
local buf = vim.api.nvim_get_current_buf()
assert(comments.entries[buf] and comments.entries[buf].draft.text == 'Restore exact captured draft\nwithout publishing')
comments.context(buf)
assert(vim.wait(4000, function() return vim.api.nvim_get_current_buf() ~= buf end))
assert(vim.api.nvim_buf_get_lines(0, 0, -1, false)[1] == 'local new = true')
assert(vim.b.humanlayer_diff_status == nil or vim.b.humanlayer_diff_status:find('Historical'))
vim.ui.select = function(items, _, callback)
  for _, item in ipairs(items) do if item.submitted == 'lose-save-response' then callback(item); return end end
  error('Unknown save draft not restored')
end
comments.restore('task')
vim.ui.select = select
local unknown = vim.api.nvim_get_current_buf()
assert(comments.entries[unknown].draft.outcome == 'unknown')
vim.cmd('write')
vim.cmd('HumanLayerCommentReconcile')
assert(vim.wait(3000, function() return comments.entries[unknown].draft.outcome == 'saved' end))
local feedback = require('humanlayer.feedback')
local saved
for _, record in ipairs(require('humanlayer.drafts').list(store.context, 'feedback:task')) do
  if record.submitted and record.submitted:find('lose-delivery-response', 1, true) then saved = record end
end
assert(saved and saved.text == 'Newer feedback after uncertain delivery' and saved.submission.mode == 'interrupt')
local restored = feedback.open('task', saved)
assert(feedback.entries[restored].draft.outcome == 'unknown')
assert(feedback.entries[restored].draft.feedback.sessionId == 'session-1')
vim.cmd('write'); vim.cmd('write!')
assert(feedback.entries[restored].draft.outcome == 'unknown' and feedback.entries[restored].draft.text == saved.text, 'Full editor restart preserves exact submitted and newer feedback without replay')
bridge.shutdown()
assert(vim.wait(3000, function() return bridge.child == nil end))
