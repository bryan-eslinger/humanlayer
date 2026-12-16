local store = require('humanlayer.store')
local launcher = require('humanlayer.launcher')
local workflow = require('humanlayer.pickers.workflow')
local helpers = dofile(vim.env.HUMANLAYER_TEST_SPEC .. '/picker_helpers.lua')
local function pick(value)
  local picker
  assert(vim.wait(5000, function()
    local ok, current = pcall(require('telescope.actions.state').get_current_picker, vim.api.nvim_get_current_buf())
    if ok then picker = current end
    return picker ~= nil
  end), 'Workflow Telescope picker did not open')
  helpers.choose(picker, value)
end
for index = 0, 1 do
  local task = '019b0df1-0000-7000-8000-00000000005' .. index
  local source = '019b0df1-0000-7000-8000-00000000006' .. index
  local before = #launcher.launches
  workflow.open(task, source)
  pick('next'); pick('host-selected'); pick('1'); pick('1'); pick('4'); pick('3')
  assert(vim.wait(5000, function() return #launcher.launches == before + 1 end))
  local entry = launcher.launches[#launcher.launches]
  assert(entry.state == 'editing' and entry.input.effort == 'high' and entry.input.permissionsMode == 'bypass')
  local prompt = '/rpi:create-prd .humanlayer/tasks/' .. (index == 0 and 'directory-workflow' or 'project-workflow')
  assert(table.concat(vim.api.nvim_buf_get_lines(entry.buffer, 0, -1, false), '\n') == prompt)
  vim.cmd('hide')
  assert(entry.state == 'editing' and not entry.prepared, 'Picker selection and closing never create a workflow session')
  require('humanlayer.views').content(entry.buffer)
  if index == 1 then vim.api.nvim_buf_set_lines(entry.buffer, -1, -1, false, { 'Lose workflow response' }) end
  vim.cmd('write'); vim.cmd('write')
  assert(vim.wait(10000, function() return not store.stale and (entry.state == 'created' or entry.state == 'unknown') end))
  if index == 0 then
    assert(entry.state == 'created')
    local count = #launcher.launches
    workflow.open(task, source); pick('next')
    assert(vim.wait(5000, function() return vim.api.nvim_buf_get_name(0) == 'humanlayer://session/' .. entry.prepared.sessionId end))
    assert(#launcher.launches == count, 'Existing next-phase sibling opens without preparing another launch')
  else
    assert(entry.state == 'unknown' and entry.prepared.taskId == task)
    vim.api.nvim_buf_set_lines(entry.buffer, 1, -1, false, { 'Newer workflow instructions remain private' })
    launcher.preserve(entry)
  end
end
print('Phase 9 real Telescope workflow settings, explicit write, sibling reuse and uncertain launch passed')
