local M = {}
function M.entries()
  local entries = {}
  for _, host in pairs(require('humanlayer.store').entities) do
    if host.kind == 'host' then
      local label = host.name .. ' [' .. (host.online and 'Online' or 'Offline') .. '] - ' .. tostring(require('humanlayer.hosts').freshness(host))
      table.insert(entries, { value = host.id, display = (label:gsub('[%c]', ' ')), ordinal = label })
    end
  end
  table.sort(entries, function(a, b) return a.ordinal < b.ordinal end)
  return entries
end
function M.open()
  local ok, pickers = pcall(require, 'telescope.pickers')
  if not ok then vim.notify('Install Telescope and plenary.nvim to search hosts', vim.log.levels.ERROR); return end
  require('humanlayer.subscriptions').acquire('host-picker')
  local finders, actions, state = require('telescope.finders'), require('telescope.actions'), require('telescope.actions.state')
  local function finder() return finders.new_table({ results = M.entries(), entry_maker = function(entry) return entry end }) end
  local picker = pickers.new({}, { prompt_title = 'Search hosts', finder = finder(), sorter = require('telescope.config').values.generic_sorter({}),
    attach_mappings = function(buffer)
      actions.select_default:replace(function()
        local entry = state.get_selected_entry(); actions.close(buffer)
        if entry then require('humanlayer.hosts').open(entry.value) end
      end)
      return true
    end })
  picker:find()
  local function refresh() if vim.api.nvim_buf_is_valid(picker.prompt_bufnr) then picker:refresh(finder(), { reset_prompt = false }) end end
  local release = require('humanlayer.store').watch(refresh)
  local timer = vim.uv.new_timer(); timer:start(1000, 1000, vim.schedule_wrap(refresh))
  vim.api.nvim_create_autocmd('BufWipeout', { buffer = picker.prompt_bufnr, once = true, callback = function()
    release(); timer:stop(); timer:close(); require('humanlayer.subscriptions').release('host-picker')
  end })
end
return M
