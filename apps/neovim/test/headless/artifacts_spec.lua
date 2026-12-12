local store, subscriptions = require('humanlayer.store'), require('humanlayer.subscriptions')
local artifacts, comments = require('humanlayer.artifacts'), require('humanlayer.comments')
local original = package.loaded['humanlayer.bridge']
store.context = { accountId = 'artifact-user', organizationId = 'artifact-org', environment = 'test', apiOrigin = 'http://localhost:1', syncOrigin = 'http://localhost:2' }
store.state, store.stale, subscriptions.ready = 'ready', false, true
local calls, freeze_callback, save_callback, serial = {}, nil, nil, 0
package.loaded['humanlayer.bridge'] = { ensure = function() end, request = function(method, input, callback)
  table.insert(calls, { method = method, input = vim.deepcopy(input) })
  if method == 'artifact.subscribe' then serial = serial + 1; callback(nil, { subscriptionId = 'artifact-sub', generation = 'gen-' .. serial })
  elseif method == 'review.subscribe' then callback(nil, { subscriptionId = 'artifact-comments', generation = 'review-gen' })
  elseif method == 'artifact.freeze' then freeze_callback = function() callback(nil, { id = 'artifact-draft', taskId = 'artifact-task', artifactId = 'stable-id', artifactHandle = input.handle, start = input.start, ['end'] = input['end'], location = 'Captured text', excerpt = 'second' }) end
  elseif method == 'review.saveComment' then save_callback = callback
  else callback(nil, {}) end
end }
local capture = { taskId = 'artifact-task', artifactId = 'stable-id', fileName = 'plan.md', handle = 'immutable-original', content = 'first\nsecond\nlast' }
local buf = artifacts.retained(capture)
assert(vim.b[buf].humanlayer_artifact.content == nil, 'Metadata does not duplicate artifact content')
assert(not pcall(vim.cmd, 'write! /tmp/forbidden-artifact-copy'), 'Readonly review buffers reject alternate writes')
artifacts.acquire('artifact-task', 'tree')
local generation = store.artifacts['artifact-task'].subscription.generation
artifacts.event({ taskId = 'artifact-task', subscriptionId = 'artifact-sub', generation = 'obsolete', seq = 1, kind = 'snapshot', entities = { { id = 'bad' } } })
assert(#store.artifacts['artifact-task'].entities == 0)
artifacts.event({ taskId = 'artifact-task', subscriptionId = 'artifact-sub', generation = generation, seq = 1, kind = 'snapshot', entities = { { id = 'stable-id', fileName = 'renamed.md' } } })
assert(not store.artifacts['artifact-task'].stale)
artifacts.event({ taskId = 'artifact-task', subscriptionId = 'artifact-sub', generation = generation, seq = 3, kind = 'snapshot', entities = {} })
assert(store.artifacts['artifact-task'].stale and store.artifacts['artifact-task'].subscription.generation ~= generation, 'Gaps acquire a fresh snapshot')
vim.cmd('2HumanLayerComment')
assert(calls[#calls].input.handle == 'immutable-original' and calls[#calls].input.start == 6 and calls[#calls].input['end'] == 12)
freeze_callback()
local draftbuf = vim.api.nvim_get_current_buf()
local entry = comments.entries[draftbuf]
assert(entry.draft.review.artifactHandle == 'immutable-original')
vim.api.nvim_buf_set_lines(draftbuf, 0, -1, false, { 'Artifact-only feedback' })
local save = require('humanlayer.drafts').save
require('humanlayer.drafts').save = function() return nil end
local count = #calls
vim.cmd('write')
assert(#calls == count, 'Failed local persistence blocks artifact mutation')
require('humanlayer.drafts').save = save
vim.cmd('write')
assert(calls[#calls].method == 'review.saveComment' and calls[#calls].input.draft.artifactId == 'stable-id')
vim.api.nvim_buf_set_lines(draftbuf, 0, -1, false, { 'Newer draft during save' })
save_callback(nil, { outcome = 'saved' })
assert(vim.api.nvim_buf_get_lines(draftbuf, 0, 1, false)[1] == 'Newer draft during save')
vim.api.nvim_set_current_buf(buf)
vim.bo[buf].modifiable = true
vim.api.nvim_buf_set_lines(buf, 1, 2, false, { 'locally changed text' })
count = #calls
vim.cmd('2HumanLayerComment')
assert(#calls == count, 'Local edits cannot acquire captured offsets')
vim.bo[buf].modifiable = false
artifacts.release('artifact-task', 'tree')
assert(artifacts.interests['artifact-task'], 'Hidden source buffers retain metadata ownership')
vim.api.nvim_buf_delete(buf, { force = true })
assert(artifacts.interests['artifact-task'] == nil)
local old_context = vim.deepcopy(store.context)
store.context.accountId = 'other-user'
count = #calls
comments.save(draftbuf)
assert(#calls == count)
store.context = old_context
vim.api.nvim_buf_delete(draftbuf, { force = true })
for _, call in ipairs(calls) do assert(call.method ~= 'session.open' and call.method ~= 'diff.open' and call.method ~= 'session.sendPrompt') end
package.loaded['humanlayer.bridge'] = original
