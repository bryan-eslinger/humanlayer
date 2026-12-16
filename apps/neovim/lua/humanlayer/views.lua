local M = { sessions = {} }
function M.buffer(name)
  local buffer = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buffer, name)
  vim.bo[buffer].buftype = 'nofile'
  vim.bo[buffer].bufhidden = 'hide'
  vim.bo[buffer].swapfile = false
  vim.bo[buffer].undofile = false
  vim.bo[buffer].filetype = 'humanlayer'
  vim.bo[buffer].modifiable = false
  return buffer
end
function M.write(buffer, lines)
  vim.bo[buffer].modifiable = true
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
  vim.bo[buffer].modifiable = false
end
function M.content(buffer)
  local tree = require('humanlayer.tree')
  local target
  for _, window in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if window ~= tree.window and vim.api.nvim_win_get_config(window).relative == '' then target = window; break end
  end
  if not target then vim.cmd('botright vsplit'); target = vim.api.nvim_get_current_win() end
  vim.api.nvim_win_set_buf(target, buffer)
  vim.api.nvim_set_current_win(target)
end
function M.session(id)
  return require('humanlayer.conversation').open(id)
end
function M.composer(transcript, draft)
  if not transcript then return end
  local history, editor
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local buffer = vim.api.nvim_win_get_buf(win)
    if buffer == transcript then history = win end
    if buffer == draft then editor = win end
  end
  if not history then
    if editor then vim.api.nvim_set_current_win(editor); vim.cmd('aboveleft split')
    else
      local current = vim.api.nvim_get_current_buf()
      if vim.api.nvim_buf_get_name(current) ~= '' or vim.bo[current].modified then vim.cmd('belowright split') end
    end
    history = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(history, transcript)
  end
  if not editor then
    vim.api.nvim_set_current_win(history)
    vim.cmd('belowright split')
    editor = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(editor, draft)
  end
  vim.api.nvim_set_current_win(editor)
  require('humanlayer.subscriptions').reconcile_sessions()
end
return M
