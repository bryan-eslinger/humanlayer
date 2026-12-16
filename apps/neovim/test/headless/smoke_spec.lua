local config = require('humanlayer.config')
config.setup({ node = vim.env.HUMANLAYER_TEST_NODE or 'node', bridge = vim.env.HUMANLAYER_TEST_RUNTIME .. '/dist/bridge.js',
  environment = 'local', apiOrigin = 'http://localhost:8700', syncOrigin = 'http://localhost:8888' })
local store = require('humanlayer.store')
local bridge = require('humanlayer.bridge')
local tree = require('humanlayer.tree')
tree.open()
assert(vim.wait(5000, function() return store.state == 'auth-required' and bridge.child == nil end), 'Installed production bundle must run on Node and report missing CLI login')
assert(bridge.blocked, 'Missing login must stop automatic restarts')
assert(not store.subscription)
config.setup({ bridge = vim.env.HUMANLAYER_TEST_RUNTIME .. '/dist/test-bridge.js' })
bridge.restart()
assert(vim.wait(5000, function() return not store.stale end), 'Real Node bridge did not supply a snapshot')
assert(#store.tasks() == 8)
tree.select_task('t1')
local window, buffer, child, generation = tree.window, tree.buffer, bridge.child, store.subscription.generation
for index, row in ipairs(tree.rows) do
  if row.key == 'task:t1' then vim.api.nvim_win_set_cursor(window, { index + 2, 0 }) end
end
bridge.restart()
assert(store.stale)
assert(vim.wait(5000, function() return not store.stale and bridge.child ~= child end), 'Manual restart did not recover')
assert(store.subscription.generation ~= generation)
assert(tree.window == window and tree.buffer == buffer and tree.expanded['task:t1'])
assert(tree.rows[vim.api.nvim_win_get_cursor(window)[1] - 2].key == 'task:t1')
require('humanlayer.pickers.tasks').open()
local picker = require('telescope.actions.state').get_current_picker(vim.api.nvim_get_current_buf())
assert(picker)
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<Esc>', true, false, true), 'xt', false)
require('telescope.actions').close(picker.prompt_bufnr)
local active = store.subscription
require('humanlayer.subscriptions').event({ subscriptionId = active.subscriptionId, generation = active.generation,
  seq = store.seq + 2, kind = 'remove', entityId = 'task:t1' })
assert(store.stale)
assert(vim.wait(5000, function() return not store.stale and store.subscription.generation ~= active.generation end), 'Gap did not restore snapshot')
local before_crash = bridge.child
before_crash.terminate()
assert(vim.wait(5000, function() return not store.stale and bridge.child and bridge.child ~= before_crash end), 'Automatic restart failed')
dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/conversation_smoke_spec.lua')
dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/attention_smoke_spec.lua')
dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/navigation_smoke_spec.lua')
bridge.shutdown()
assert(vim.wait(5000, function() return bridge.child == nil end), 'Owned Node child did not exit')
