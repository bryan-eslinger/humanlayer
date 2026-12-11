local M = {}
function M.entries()
  local entries = {}
  for _, entry in ipairs(require('humanlayer.store').tasks()) do
    local statuses = {}
    for _, session in ipairs(entry.sessions) do table.insert(statuses, session.status) end
    local label = entry.task.name .. ' / ' .. entry.project
    if #statuses > 0 then label = label .. ' [' .. table.concat(statuses, ', ') .. ']' end
    label = label .. require('humanlayer.store').signals(entry.unread, entry.attention)
    if require('humanlayer.store').stale then label = label .. ' (stale)' end
    table.insert(entries, { value = entry.task.id, display = label:gsub('[%c]', ' '), ordinal = label })
  end
  return entries
end
function M.open()
  local ok, pickers = pcall(require, 'telescope.pickers')
  if not ok then
    vim.notify('Install Telescope and plenary.nvim to search HumanLayer tasks', vim.log.levels.ERROR)
    return
  end
  local store = require('humanlayer.store')
  require('humanlayer.subscriptions').acquire('task-picker')
  local finders = require('telescope.finders')
  local actions = require('telescope.actions')
  local state = require('telescope.actions.state')
  local function finder() return finders.new_table({ results = M.entries(), entry_maker = function(entry) return entry end }) end
  local picker = pickers.new({}, {
    prompt_title = 'Search tasks' .. (store.stale and ' (stale)' or ''),
    finder = finder(),
    sorter = require('telescope.config').values.generic_sorter({}),
    attach_mappings = function(buffer)
      actions.select_default:replace(function()
        local entry = state.get_selected_entry()
        actions.close(buffer)
        if entry then require('humanlayer.tree').select_task(entry.value) end
      end)
      return true
    end,
  })
  picker:find()
  local release = store.watch(function()
    if vim.api.nvim_buf_is_valid(picker.prompt_bufnr) then
      picker.prompt_title = 'Search tasks' .. (store.stale and ' (stale)' or '')
      picker:refresh(finder(), { reset_prompt = false })
    end
  end)
  vim.api.nvim_create_autocmd('BufWipeout', { buffer = picker.prompt_bufnr, once = true, callback = function()
    release()
    require('humanlayer.subscriptions').release('task-picker')
  end })
end
return M
