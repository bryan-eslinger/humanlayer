local associations, drafts = require('humanlayer.associations'), require('humanlayer.drafts')
local context = { accountId = 'orchestrator-user', organizationId = 'organization', environment = 'test', apiOrigin = 'http://localhost:1', syncOrigin = 'http://localhost:2' }
assert(associations.set(context, 'project', 'session'))
assert(associations.read(context, 'project') == 'session')
for field in pairs(context) do
  local other = vim.deepcopy(context); other[field] = other[field] .. '-other'
  assert(associations.read(other, 'project') == nil)
end
assert(associations.read(context, 'renamed-project') == nil)
assert(associations.set(context, 'project', 'replacement'))
assert(associations.read(context, 'project') == 'replacement')
local fork = drafts.new(context, 'association:project')
fork.text, fork.association = 'concurrent-session', true
assert(drafts.save(fork))
local _, conflict = associations.read(context, 'project')
assert(conflict == 'conflict')
assert(associations.set(context, 'project', 'explicit-replacement'))
assert(associations.read(context, 'project') == 'explicit-replacement')
assert(associations.set(context, 'project', nil))
assert(associations.read(context, 'project') == nil)
local store = require('humanlayer.store')
store.context, store.state, store.stale = context, 'ready', false
local original = package.loaded['humanlayer.bridge']
local old_select = vim.ui.select
local calls, outcome, validation, send_callback = {}, 'queued', nil, nil
local child = {}
package.loaded['humanlayer.bridge'] = { child = child, ensure = function() end, request = function(method, input, callback)
  table.insert(calls, method)
  if method == 'orchestrator.validate' then
    if validation then validation(callback) else callback(nil, {}) end
  elseif method == 'orchestrator.instructions' then callback(nil, { projectId = 'project', sessionId = 'session', text = 'Starter instructions\nexact text' })
  elseif method == 'session.sendPrompt' then send_callback = function() callback(nil, { outcome = outcome }) end
  else callback(nil, { subscriptionId = 'assoc-sub', generation = 'assoc-gen' }) end
end }
vim.ui.select = function(_, _, callback) callback('Cancel') end
local orchestrator, composer = require('humanlayer.orchestrator'), require('humanlayer.composer')
orchestrator.associate('project', 'session', context)
orchestrator.open('project')
for _, method in ipairs(calls) do assert(method ~= 'session.sendPrompt') end
orchestrator.preview('project', 'session', context)
local preview = vim.api.nvim_get_current_buf()
local buffer = composer.buffers[require('humanlayer.state_paths').scope(context) .. ':session']
assert(composer.entries[buffer].draft.text == 'Starter instructions\nexact text')
vim.cmd('HumanLayerOrchestratorConfirm')
vim.cmd('HumanLayerOrchestratorConfirm')
local count = 0
for _, method in ipairs(calls) do if method == 'session.sendPrompt' then count = count + 1 end end
assert(count == 1)
outcome = 'unknown'; send_callback()
assert(composer.entries[buffer].draft.submitted == 'Starter instructions\nexact text')
vim.api.nvim_buf_delete(preview, { force = true })
vim.api.nvim_buf_delete(buffer, { force = true })
local restored = composer.open('session')
assert(composer.entries[restored].draft.outcome == 'unknown')
assert(composer.entries[restored].draft.orchestrator.projectId == 'project')
orchestrator.preview('project', 'session', context)
vim.cmd('HumanLayerOrchestratorConfirm')
local function send_count()
  local total = 0
  for _, method in ipairs(calls) do if method == 'session.sendPrompt' then total = total + 1 end end
  return total
end
assert(send_count() == 1, 'Unknown send needs explicit resend confirmation; cancellation does not send')
-- An old validation must not dispatch through a newly started child.
composer.entries[restored].draft.submitted = nil
validation = function(callback)
  package.loaded['humanlayer.bridge'].child = {}
  callback(nil, {})
end
composer.send(restored, 'normal')
local sends = 0
for _, method in ipairs(calls) do if method == 'session.sendPrompt' then sends = sends + 1 end end
assert(sends == 1)
validation = function(callback) callback({ code = -32004 }) end
orchestrator.open('project')
assert(associations.read(context, 'project') == 'session', 'Unavailable associations remain until explicitly replaced or cleared')
vim.api.nvim_buf_delete(restored, { force = true })

-- A delayed read from an obsolete bridge cannot change the local association.
validation = function(callback)
  package.loaded['humanlayer.bridge'].child = {}
  callback(nil, {})
end
orchestrator.associate('project', 'obsolete-session', context)
assert(associations.read(context, 'project') == 'session')
validation = nil

-- Existing ordinary text must never be replaced by starter instructions.
local ordinary = composer.open('ordinary-session')
vim.api.nvim_buf_set_lines(ordinary, 0, -1, false, { 'Existing ordinary draft' })
orchestrator.preview('project', 'ordinary-session', context)
assert(table.concat(vim.api.nvim_buf_get_lines(ordinary, 0, -1, false), '\n') == 'Existing ordinary draft')
assert(not composer.entries[ordinary].draft.orchestrator)
vim.api.nvim_buf_delete(ordinary, { force = true })

-- Edits and restarts expire previews without sending; local failures block them.
orchestrator.preview('project', 'preview-session', context)
local stale_preview = vim.api.nvim_get_current_buf()
local staged = composer.buffers[require('humanlayer.state_paths').scope(context) .. ':preview-session']
vim.api.nvim_buf_set_lines(staged, 0, -1, false, { 'Edited starter' })
vim.api.nvim_buf_call(stale_preview, function() vim.cmd('HumanLayerOrchestratorConfirm') end)
assert(send_count() == 1)
orchestrator.preview('project', 'preview-session', context)
local restart_preview = vim.api.nvim_get_current_buf()
package.loaded['humanlayer.bridge'].child = {}
vim.api.nvim_buf_call(restart_preview, function() vim.cmd('HumanLayerOrchestratorConfirm') end)
assert(send_count() == 1)
local saved = drafts.save
drafts.save = function() return false end
orchestrator.preview('project', 'preview-session', context)
assert(not vim.api.nvim_buf_get_name(0):find('humanlayer://orchestrator-preview/', 1, true))
assert(send_count() == 1)
drafts.save = saved

-- A known rejected initialization retains exact text and project metadata.
orchestrator.preview('project', 'preview-session', context)
vim.cmd('HumanLayerOrchestratorConfirm')
outcome = 'rejected'; send_callback()
assert(composer.entries[staged].draft.text == 'Edited starter')
assert(composer.entries[staged].draft.orchestrator.projectId == 'project')
assert(composer.entries[staged].draft.outcome == 'rejected')
vim.api.nvim_buf_delete(staged, { force = true })
vim.ui.select, package.loaded['humanlayer.bridge'] = old_select, original
