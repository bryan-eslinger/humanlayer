local M = { sessions = {} }
function M.visible(id)
  local conversation = package.loaded['humanlayer.conversation']
  local buffer = conversation and conversation.buffers[id]
  if not buffer then return false end
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_buf(win) == buffer then return true end
  end
  return false
end
function M.observe(previous, entity)
  if entity.kind == 'session' and previous and previous.status ~= 'Idle' and entity.status == 'Idle' and not M.visible(entity.id) then
    M.sessions[entity.id] = true
  end
end
function M.view(id)
  if M.sessions[id] then
    M.sessions[id] = nil
    require('humanlayer.store').changed()
  end
end
function M.reset() M.sessions = {} end
return M
