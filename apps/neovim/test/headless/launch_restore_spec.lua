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
local launcher = require('humanlayer.launcher')
local rows = require('humanlayer.pickers.collections').launch_drafts()
local restored, unsent
for _, row in ipairs(rows) do
  if row.record and not row.record.launch.input.taskId and row.record.launch.state == 'unknown' then restored = launcher.restore(row.record) end
  if row.record and row.record.text == 'Unsubmitted launch survives editor restart' then unsent = launcher.restore(row.record) end
end
assert(restored and unsent, 'Full editor restart restores both uncertain and unsubmitted launch drafts')
assert(restored.state == 'unknown' and restored.input.effort == 'high')
assert(restored.draft.submitted == 'A harmless fake-backend task\n\n  exact text')
local newer = table.concat(vim.api.nvim_buf_get_lines(restored.buffer, 0, -1, false), '\n')
assert(newer == 'Newer launch draft after uncertain creation\n\n  exact text')
launcher.prepare(restored); launcher.send(restored)
launcher.reconcile(restored)
assert(vim.wait(5000, function() return restored.state == 'created' end), 'Saved exact identity reconciles read-only after editor restart')
assert(table.concat(vim.api.nvim_buf_get_lines(restored.buffer, 0, -1, false), '\n') == newer)
assert(unsent.state == 'editing')
dofile(vim.env.HUMANLAYER_TEST_SPEC .. '/workflow_restore_spec.lua')
bridge.shutdown()
assert(vim.wait(3000, function() return bridge.child == nil end))
