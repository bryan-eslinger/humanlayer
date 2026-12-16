local launcher = require('humanlayer.launcher')
local rows = require('humanlayer.pickers.collections').launch_drafts()
local entry
for _, row in ipairs(rows) do
  if row.record and row.record.launch.input.taskId and row.record.launch.state == 'unknown' then entry = launcher.restore(row.record) end
end
assert(entry and entry.input.effort == 'high' and entry.input.permissionsMode == 'bypass')
assert(entry.draft.submitted:find('Lose workflow response', 1, true))
local newer = table.concat(vim.api.nvim_buf_get_lines(entry.buffer, 0, -1, false), '\n')
assert(newer:find('Newer workflow instructions remain private', 1, true))
vim.cmd('write'); launcher.send(entry)
assert(entry.state == 'unknown', 'A restored uncertain next-session write cannot replay')
vim.cmd('HumanLayerReconcile')
assert(vim.wait(5000, function() return entry.state == 'created' end))
assert(table.concat(vim.api.nvim_buf_get_lines(entry.buffer, 0, -1, false), '\n') == newer)
print('Phase 9 full editor restart reconciles workflow identity without replay or losing newer instructions')
