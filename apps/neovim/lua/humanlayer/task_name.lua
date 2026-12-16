local M = { entries = {} }
function M.open(taskId)
  local store = require('humanlayer.store')
  local task = store.entities['task:' .. taskId]
  if not task or store.stale then return end
  local context = vim.deepcopy(store.context)
  local buf = vim.api.nvim_create_buf(true, false)
  local entry = { original = task.name, context = context, taskId = taskId }
  M.entries[buf] = entry
  vim.api.nvim_buf_set_name(buf, 'humanlayer://task-name/' .. taskId .. '/' .. require('humanlayer.state_paths').id())
  vim.bo[buf].buftype, vim.bo[buf].bufhidden = 'acwrite', 'hide'
  vim.bo[buf].swapfile, vim.bo[buf].undofile, vim.bo[buf].modeline = false, false, false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { task.name })
  vim.bo[buf].modified = false
  local function cancel()
    vim.cmd('stopinsert')
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { entry.original })
    vim.bo[buf].modified = false
  end
  for _, key in ipairs({ 'i', 'R' }) do vim.keymap.set('n', key, function()
    if entry.pending or entry.unknown then return '' end
    return key
  end, { buffer = buf, expr = true, desc = 'Edit task name' }) end
  vim.api.nvim_buf_create_user_command(buf, 'HumanLayerTaskNameCancel', cancel, {})
  vim.keymap.set({ 'n', 'i' }, '<Esc>', '<Esc><Cmd>HumanLayerTaskNameCancel<CR>', { buffer = buf, desc = 'Discard task rename' })
  vim.api.nvim_create_autocmd('BufWriteCmd', { buffer = buf, callback = function(event)
    if event.match ~= vim.api.nvim_buf_get_name(buf) then error('Use :write to rename this task; alternate destinations are disabled.') end
    if entry.pending or entry.unknown or not vim.deep_equal(context, store.context) then return end
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    if #lines ~= 1 or not lines[1]:find('%S') then vim.notify('Enter a task name on one line.', vim.log.levels.WARN); return end
    local name, tick = lines[1], vim.api.nvim_buf_get_changedtick(buf)
    entry.pending = true
    require('humanlayer.task_actions').run('tasks.rename', { taskId = taskId, name = name }, function(outcome)
      entry.pending, entry.unknown = false, outcome == 'unknown'
      if outcome == 'applied' then
        entry.original = name
        if vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_get_changedtick(buf) == tick then
          vim.bo[buf].modified = false
        end
      end
    end)
  end })
  vim.api.nvim_create_autocmd({ 'FileWriteCmd', 'FileAppendCmd' }, { buffer = buf, callback = function() error('Use :write to rename this task; alternate destinations are disabled.') end })
  vim.api.nvim_create_autocmd('BufWipeout', { buffer = buf, once = true, callback = function() M.entries[buf] = nil end })
  require('humanlayer.views').content(buf)
  vim.wo.winbar = 'Task name | i / R edits | :w saves | Esc discards | Ctrl-O :w saves from insert mode'
  return buf
end
return M
