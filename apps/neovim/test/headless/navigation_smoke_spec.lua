local store, conversation = require('humanlayer.store'), require('humanlayer.conversation')
local destinations = require('humanlayer.pickers.destinations')
local helper = dofile(vim.env.HUMANLAYER_TEST_SPEC .. '/picker_helpers.lua')
vim.o.columns, vim.o.lines = 180, 50
vim.cmd('tabnew')
local tab, unrelated = vim.api.nvim_get_current_tabpage(), vim.api.nvim_get_current_win()
local file = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_name(file, 'unrelated-installed-navigation')
vim.api.nvim_buf_set_lines(file, 0, -1, false, { 'Unrelated editor text survives installed navigation' })
local picker = destinations.open('sessions')
helper.preview(picker, 'Enter: reuse HumanLayer area')
helper.choose(picker, 's1')
local history, transcript = vim.api.nvim_get_current_win(), conversation.buffers.s1
assert(history ~= unrelated and vim.api.nvim_win_get_buf(unrelated) == file)
assert(vim.wait(5000, function() return store.conversations.s1 and not store.conversations.s1.stale end))
local p = require('humanlayer.transcript_view').projections[transcript]
vim.api.nvim_win_set_cursor(history, { p.folds[1].first, 0 }); vim.cmd('normal! zo')
vim.api.nvim_win_set_cursor(history, { 2, 0 })
picker = destinations.open('sessions'); helper.choose(picker, 's2')
assert(vim.api.nvim_get_current_win() == history and not require('humanlayer.subscriptions').sessions.s1)
picker = destinations.open('sessions'); helper.choose(picker, 's1')
assert(vim.api.nvim_get_current_win() == history and vim.api.nvim_win_get_cursor(history)[1] == 2)
assert(vim.fn.foldclosed(p.folds[1].first) == -1, 'Installed round trip preserves open native activity folds')
picker = destinations.open('sessions'); helper.choose(picker, 's2', 'select_vertical')
assert(vim.api.nvim_win_get_buf(history) == transcript, 'Explicit split leaves the source session visible')
picker = destinations.open('sessions'); helper.choose(picker, 's1', 'select_tab')
assert(vim.api.nvim_get_current_tabpage() ~= tab)
assert(require('humanlayer.subscriptions').sessions.s1 and not require('humanlayer.subscriptions').sessions.s2)
vim.api.nvim_set_current_tabpage(tab)
assert(vim.api.nvim_win_get_buf(unrelated) == file)
local collections = require('humanlayer.pickers.collections')
local unknown
for _, row in ipairs(collections.drafts()) do
  if row.session == 's1' and row.record and row.record.kind == 'message' and row.record.outcome == 'unknown' then unknown = row end
end
assert(unknown, 'Installed recovery picker exposes the accepted-but-lost submission')
picker = collections.open('drafts'); helper.choose(picker, unknown.value)
assert(vim.b.humanlayer_send_outcome == 'unknown' and vim.api.nvim_buf_get_lines(0, 0, -1, false)[1] == 'lose-response')
print('Phase 7 installed bridge/editor Telescope navigation and unknown-draft recovery passed without submission')
