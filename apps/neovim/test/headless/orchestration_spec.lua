require('humanlayer.config').setup({ node = vim.env.HUMANLAYER_TEST_NODE, bridge = vim.env.HUMANLAYER_TEST_RUNTIME .. '/dist/test-bridge.js' })
local store, bridge = require('humanlayer.store'), require('humanlayer.bridge')
local orchestrator, composer = require('humanlayer.orchestrator'), require('humanlayer.composer')
local launcher = require('humanlayer.launcher')
require('humanlayer.tree').open()
assert(vim.wait(5000, function() return not store.stale end))
local project = '019b0df1-0000-7000-8000-000000000001'
vim.ui.select = function(items, options, callback)
  if options.prompt:find('Create the task shown', 1, true) then callback('Create task')
  elseif options.prompt:find('orchestrator actions', 1, true) then callback('Cancel')
  else callback(items[1]) end
end
vim.ui.input = function(options, callback) callback(options.prompt == 'Task name: ' and 'Orchestration acceptance' or 'opus') end
orchestrator.create(project, vim.deepcopy(store.context))
local helpers = dofile(vim.env.HUMANLAYER_TEST_SPEC .. '/picker_helpers.lua')
for _ = 1, 7 do
  local picker
  assert(vim.wait(5000, function()
    local ok, current = pcall(require('telescope.actions.state').get_current_picker, vim.api.nvim_get_current_buf())
    if ok then picker = current end
    return picker ~= nil
  end))
  helpers.choose(picker, '1')
end
assert(vim.wait(5000, function() return #launcher.launches > 0 end))
local launch = launcher.launches[1]
assert(launch.input.projectId == project and launch.input.preset == 'freeform')
vim.cmd('HumanLayerCreate')
assert(vim.wait(5000, function() return vim.api.nvim_buf_get_name(0):find('humanlayer://orchestrator-preview/', 1, true) ~= nil end))
local id, task = launch.prepared.sessionId, launch.prepared.taskId
assert(require('humanlayer.associations').read(store.context, project) == id)
assert(vim.wait(5000, function() return store.entities['task:' .. task] ~= nil end), 'Worker launch appears through ordinary overview')
vim.cmd('HumanLayerOrchestratorConfirm')
vim.cmd('HumanLayerOrchestratorConfirm')
local buffer = composer.buffers[require('humanlayer.state_paths').scope(store.context) .. ':' .. id]
assert(vim.wait(5000, function() return composer.entries[buffer].draft.outcome == 'queued' end))
assert(vim.wait(5000, function() return store.conversations[id] and next(store.conversations[id].entities) ~= nil end), 'Conversation streams through ordinary session path')
local summary = assert(store.entities['request:orchestration-approval'])
require('humanlayer.requests').inspect(summary)
local response
assert(vim.wait(5000, function()
  for _, entry in pairs(require('humanlayer.request_view').entries) do if entry.response.request.id == summary.id then response = entry; return true end end
end))
local row
for line, index in pairs(response.rows) do if index == 3 then row = line end end
vim.api.nvim_win_set_cursor(0, { row, 0 })
vim.api.nvim_feedkeys(' ', 'xt', false)
vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'Acceptance answer' })
vim.cmd('write')
assert(vim.wait(5000, function() return response.response.outcome == 'resolved' end))
local subscriptions, diff = require('humanlayer.subscriptions'), require('humanlayer.diff')
subscriptions.acquire_diff(task)
assert(vim.wait(5000, function() return store.diffs[task] and #store.diffs[task].files == 1 end))
local view = diff.open(task, store.diffs[task].files[1])
assert(vim.wait(5000, function() return diff.loaded(view) ~= nil end))
vim.api.nvim_set_current_buf(view.buffers[2]); vim.cmd('HumanLayerComment')
local comments, review = require('humanlayer.comments'), require('humanlayer.review')
assert(vim.wait(5000, function() return comments.entries[vim.api.nvim_get_current_buf()] ~= nil end))
local commentbuf = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_lines(commentbuf, 0, -1, false, { 'Orchestration acceptance feedback' })
vim.cmd('write')
assert(vim.wait(5000, function() return comments.entries[commentbuf].draft.outcome == 'saved' end))
local list = review.open(task)
assert(vim.wait(5000, function() return store.reviews[task] and #store.reviews[task].entities == 1 end))
review.prepare(task)
assert(vim.wait(5000, function() return require('humanlayer.feedback').entries[vim.api.nvim_get_current_buf()] ~= nil end))
local preview = vim.api.nvim_get_current_buf()
vim.cmd('write')
assert(vim.wait(5000, function() return require('humanlayer.feedback').entries[preview].draft.outcome == 'queued' end))
assert(not store.reviews[task].entities[1].resolved)
local thread = store.reviews[task].entities[1]
vim.api.nvim_set_current_buf(list)
for line, text in ipairs(vim.api.nvim_buf_get_lines(list, 0, -1, false)) do
  if text:find(thread.id, 1, true) then vim.api.nvim_win_set_cursor(0, { line, 0 }); break end
end
vim.cmd('HumanLayerThreadResolve')
assert(vim.wait(5000, function() return store.reviews[task].entities[1].resolved end))
vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { 'Unsent orchestration draft', '  preserved after restart' })
assert(composer.persist(buffer))
local child = bridge.child
bridge.restart()
assert(vim.wait(5000, function() return not store.stale and bridge.child ~= child end))
orchestrator.open(project)
assert(composer.entries[buffer].draft.text == 'Unsent orchestration draft\n  preserved after restart')
-- A backend-accepted prompt with a lost response is retained, not replayed.
vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { 'lose-response' })
composer.send(buffer, 'normal')
assert(vim.wait(5000, function() return composer.entries[buffer].draft.outcome == 'unknown' and not store.stale end))
assert(composer.persist(buffer))
bridge.shutdown()
assert(vim.wait(3000, function() return bridge.child == nil end))
