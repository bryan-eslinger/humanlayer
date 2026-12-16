local M = { sessions = {}, areas = {} }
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
function M.content(buffer, mode)
  local tab = vim.api.nvim_get_current_tabpage()
  local area = M.areas[tab] or {}
  M.areas[tab] = area
  local target = area.history
  if target and (not vim.api.nvim_win_is_valid(target) or vim.api.nvim_win_get_tabpage(target) ~= tab or vim.api.nvim_win_get_buf(target) ~= area.buffer) then target = nil end
  if mode == 'tab' then
    vim.cmd('tabnew')
    tab = vim.api.nvim_get_current_tabpage(); area = {}; M.areas[tab] = area
    target = vim.api.nvim_get_current_win()
  elseif mode == 'horizontal' or mode == 'vertical' then
    if target then vim.api.nvim_set_current_win(target) end
    vim.cmd(mode == 'vertical' and 'belowright vsplit' or 'belowright split')
    target = vim.api.nvim_get_current_win()
  elseif not target then
    local current = vim.api.nvim_get_current_buf()
    if vim.api.nvim_buf_get_name(current) == '' and not vim.bo[current].modified and vim.bo[current].buftype == '' then
      target = vim.api.nvim_get_current_win()
    else vim.cmd('botright vsplit'); target = vim.api.nvim_get_current_win() end
  end
  require('humanlayer.transcript_view').save(target)
  area.history = target
  area.buffer = buffer
  vim.w[target].humanlayer_area = true
  vim.api.nvim_win_set_buf(target, buffer)
  vim.api.nvim_set_current_win(target)
  require('humanlayer.transcript_view').restore(target, buffer)
  return target
end
function M.session(id, mode)
  local buffer = require('humanlayer.conversation').open(id, false)
  if not buffer then return end
  local area = M.areas[vim.api.nvim_get_current_tabpage()]
  if area and area.draft and (not vim.api.nvim_win_is_valid(area.draft) or vim.api.nvim_win_get_buf(area.draft) ~= area.draft_buffer) then
    area.draft, area.draft_buffer = nil, nil
  end
  if not mode and area and area.draft then
    local composer = require('humanlayer.composer')
    local context = require('humanlayer.store').context
    local draft = context and composer.buffers[require('humanlayer.state_paths').scope(context) .. ':' .. id]
    if draft and vim.api.nvim_buf_is_valid(draft) then vim.api.nvim_win_set_buf(area.draft, draft); area.draft_buffer = draft
    else vim.api.nvim_win_close(area.draft, false); area.draft, area.draft_buffer = nil, nil end
  end
  M.content(buffer, mode)
  require('humanlayer.subscriptions').reconcile_sessions()
  require('humanlayer.unread').view(id)
  return buffer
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
      M.content(transcript)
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
  local area = M.areas[vim.api.nvim_get_current_tabpage()] or {}
  M.areas[vim.api.nvim_get_current_tabpage()] = area
  area.history, area.draft = history, editor
  area.draft_buffer = draft
  area.buffer = transcript
  vim.w[history].humanlayer_area = true
  require('humanlayer.subscriptions').reconcile_sessions()
end
return M
