local M = {}
function M.choose(picker, value, action)
  assert(picker and vim.api.nvim_buf_is_valid(picker.prompt_bufnr), 'Real Telescope prompt must exist')
  assert(vim.wait(2000, function()
    if type(picker.manager) ~= 'table' then return false end
    local index = 0
    for entry in picker.manager:iter() do
      index = index + 1
      if entry.value == value then picker:set_selection(picker:get_row(index)); return true end
    end
    return false
  end), 'Missing Telescope result: ' .. value)
  assert(require('telescope.actions.state').get_selected_entry().value == value)
  if not picker._test_drained then
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<Esc>', true, false, true), 'xt', false)
    picker._test_drained = true
  end
  require('telescope.actions')[action or 'select_default'](picker.prompt_bufnr)
  vim.wait(20, function() return false end)
end
function M.preview(picker, text)
  assert(vim.wait(2000, function()
    local buffer = picker.previewer and picker.previewer.state and picker.previewer.state.bufnr
    return buffer and vim.api.nvim_buf_is_valid(buffer) and table.concat(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), '\n'):find(text, 1, true)
  end), 'Missing real Telescope preview: ' .. text)
end
return M
