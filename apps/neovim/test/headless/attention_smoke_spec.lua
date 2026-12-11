local store = require('humanlayer.store')
local requests = require('humanlayer.requests')
local bridge = require('humanlayer.bridge')
local summary = assert(store.entities['request:request-1'])
assert(#require('humanlayer.needs_you').entries() > 0)
requests.inspect(summary)
assert(vim.wait(5000, function() return vim.api.nvim_buf_get_name(0):find('humanlayer://request/') ~= nil end))
local outcome
requests.send(summary, { action = 'answer', answers = { { selections = { 'Unit' }, text = 'Also lint' } } }, function(value) outcome = value end)
assert(vim.wait(5000, function() return outcome == 'resolved' and not store.entities['request:request-1'] end), 'Response resolves and overview removes request')
local lost = assert(store.entities['request:request-lost'])
local child = bridge.child
require('humanlayer.unread').sessions.s2 = true
requests.send(lost, { action = 'answer', answers = { { selections = {}, text = 'Response loss' } } }, function(value) outcome = value end)
assert(vim.wait(5000, function() return outcome == 'unknown' and not store.stale and bridge.child ~= child end), 'Lost response must recover without replay')
assert(not store.entities['request:request-lost'])
assert(requests.outcomes[lost.id .. ':' .. lost.revision] == 'unknown')
assert(require('humanlayer.unread').sessions.s2, 'A real child restart preserves editor-local unread')
