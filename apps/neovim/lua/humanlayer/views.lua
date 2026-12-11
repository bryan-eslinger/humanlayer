local M = { sessions = {} }
function M.buffer(name)
  local buffer = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buffer, name)
  vim.bo[buffer].buftype = 'nofile'
  vim.bo[buffer].bufhidden = 'hide'
  vim.bo[buffer].swapfile = false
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
  local buffer = M.sessions[id]
  if not buffer or not vim.api.nvim_buf_is_valid(buffer) then
    buffer = M.buffer('humanlayer://session/' .. id)
    M.sessions[id] = buffer
    local release = require('humanlayer.store').watch(function() M.render_session(id, buffer) end)
    require('humanlayer.subscriptions').acquire('session:' .. buffer)
    vim.api.nvim_create_autocmd('BufWipeout', { buffer = buffer, once = true, callback = function()
      release()
      require('humanlayer.subscriptions').release('session:' .. buffer)
      M.sessions[id] = nil
    end })
  end
  M.render_session(id, buffer)
  M.content(buffer)
end
function M.render_session(id, buffer)
  local store = require('humanlayer.store')
  local entity = store.entities['session:' .. id]
  local lines = { 'Session', store.stale and 'Offline - showing stale data' or 'Connected', '' }
  if entity then
    vim.list_extend(lines, { entity.name:gsub('[%c]', ' '), entity.status, 'Host: ' .. entity.hostId, 'Session: ' .. entity.id })
  else table.insert(lines, 'This session is no longer in your task list') end
  M.write(buffer, lines)
end
return M
