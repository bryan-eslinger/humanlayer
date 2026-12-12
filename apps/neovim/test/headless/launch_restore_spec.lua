require('humanlayer.config').setup({ node = vim.env.HUMANLAYER_TEST_NODE, bridge = vim.env.HUMANLAYER_TEST_RUNTIME .. '/dist/test-bridge.js' })
local store, bridge = require('humanlayer.store'), require('humanlayer.bridge')
require('humanlayer.tree').open()
assert(vim.wait(5000, function() return not store.stale end))
assert(#require('humanlayer.launcher').launches == 0, 'A fresh editor must not restore or send an old launch')
local created = 0
for _, entry in ipairs(store.tasks()) do
  if entry.task.name == 'Created launch' or entry.task.name == 'Existing launch' or entry.task.name == 'Lose launch response' then created = created + 1 end
end
assert(created == 3, 'A new editor reads the three authoritative created tasks without launching again')
bridge.shutdown()
assert(vim.wait(3000, function() return bridge.child == nil end))
