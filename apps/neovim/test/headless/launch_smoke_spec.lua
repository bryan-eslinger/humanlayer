local config = require('humanlayer.config')
config.setup({ node = vim.env.HUMANLAYER_TEST_NODE, bridge = vim.env.HUMANLAYER_TEST_RUNTIME .. '/dist/test-bridge.js' })
local store, bridge = require('humanlayer.store'), require('humanlayer.bridge')
require('humanlayer.tree').open()
assert(vim.wait(5000, function() return not store.stale end))
local launcher = require('humanlayer.launcher')
local old_select = vim.ui.select
vim.ui.select = function(items, _, callback) callback(items[2]) end
local function launch(name, preset, directory)
  local input = { hostId = 'host-selected', name = name, preset = preset, agent = 'claude', provider = 'anthropic', model = 'opus', effort = 'high', permissionsMode = 'default' }
  if directory then input.directory = '/existing/host/directory'
  else input.projectId = '019b0df1-0000-7000-8000-000000000001'; input.repositoryIdentity = 'github.com/example/repo' end
  local entry = launcher.edit(input)
  vim.api.nvim_buf_set_lines(entry.buffer, 0, -1, false, { 'A harmless fake-backend task', '', '  exact text' })
  vim.cmd('write')
  return entry
end
for _, example in ipairs({ { 'Created launch', 'freeform', true }, { 'Existing launch', 'rpi', false } }) do
  local entry = launch(example[1], example[2], example[3])
  assert(vim.wait(5000, function() return entry.state == 'created' end), 'Creation did not open the conversation')
  assert(vim.wait(5000, function() return store.entities['task:' .. entry.prepared.taskId] ~= nil end), 'Created task did not reach overview')
  local tree = require('humanlayer.tree')
  tree.select_task(entry.prepared.taskId)
  local found = false
  for _, row in ipairs(tree.rows) do if row.key == 'task:' .. entry.prepared.taskId then found = true end end
  assert(found, 'Created task did not reach the rendered tree')
  assert(vim.api.nvim_buf_get_name(0) == 'humanlayer://session/' .. entry.prepared.sessionId)
  assert(store.entities['session:' .. entry.prepared.sessionId].hostId == 'host-selected')
  launcher.send(entry)
end
local lost = launch('Lose launch response', 'freeform', true)
assert(vim.wait(5000, function() return lost.state == 'unknown' end), 'Lost response must have an unknown outcome')
assert(vim.wait(5000, function() return not store.stale end), 'Bridge did not recover')
launcher.send(lost)
vim.api.nvim_buf_set_lines(lost.buffer, 0, -1, false, { 'Newer launch draft after uncertain creation', '', '  exact text' })
launcher.preserve(lost)
local unsent = launcher.edit(lost.input)
vim.api.nvim_buf_set_lines(unsent.buffer, 0, -1, false, { 'Unsubmitted launch survives editor restart' })
launcher.preserve(unsent)
assert(vim.api.nvim_buf_get_lines(lost.buffer, 0, -1, false)[3] == '  exact text')
dofile(vim.env.HUMANLAYER_TEST_SPEC .. '/workflow_smoke_spec.lua')
vim.ui.select = old_select
bridge.shutdown()
assert(vim.wait(3000, function() return bridge.child == nil end))
