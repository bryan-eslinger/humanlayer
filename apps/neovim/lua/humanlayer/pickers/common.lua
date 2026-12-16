local M = { serial = 0 }
function M.entry(value, label, preview)
  label = label:gsub('[%c]', ' ')
  return { value = value, display = label, ordinal = label, preview = preview or { label } }
end
function M.open(options)
  local ok, pickers = pcall(require, 'telescope.pickers')
  if not ok then vim.notify('Install Telescope and plenary.nvim to browse HumanLayer', vim.log.levels.ERROR); return end
  local store, subscriptions = require('humanlayer.store'), require('humanlayer.subscriptions')
  M.serial = M.serial + 1
  local owner = 'picker:' .. M.serial
  subscriptions.acquire(owner)
  local context = vim.deepcopy(store.context)
  local actions, state, finders = require('telescope.actions'), require('telescope.actions.state'), require('telescope.finders')
  local function finder() return finders.new_table({ results = options.entries(), entry_maker = function(entry) return entry end }) end
  local picker = pickers.new({}, {
    prompt_title = options.title,
    results_title = store.stale and 'Cached destinations - reconnect to open' or 'Destinations',
    finder = finder(), sorter = require('telescope.config').values.generic_sorter({}),
    previewer = require('telescope.previewers').new_buffer_previewer({
      title = 'Destination preview',
      define_preview = function(self, entry)
        local lines = {}
        for _, line in ipairs(entry.preview) do
          for _, part in ipairs(vim.split(line, '\n', { plain = true })) do lines[#lines + 1] = part:gsub('[%c]', ' ') end
        end
        vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, lines)
      end,
    }),
    attach_mappings = function(buffer)
      local function select(mode)
        local entry = state.get_selected_entry()
        if not entry then return end
        if not vim.deep_equal(context, store.context) or (store.stale and not options.local_only) then
          vim.notify('Reconnect and refresh this picker before opening a destination.', vim.log.levels.WARN); return
        end
        local current
        for _, candidate in ipairs(options.entries()) do
          if candidate.value == entry.value then current = candidate; break end
        end
        if not current then vim.notify('This destination is no longer available. Choose another result.', vim.log.levels.WARN); return end
        actions.close(buffer)
        options.select(current, mode)
      end
      actions.select_default:replace(function() select() end)
      actions.select_horizontal:replace(function() select('horizontal') end)
      actions.select_vertical:replace(function() select('vertical') end)
      actions.select_tab:replace(function() select('tab') end)
      return true
    end,
  })
  picker:find()
  if options.acquire then options.acquire(picker.prompt_bufnr, owner) end
  local refresh = function()
    if vim.api.nvim_buf_is_valid(picker.prompt_bufnr) then
      -- An initially empty picker can establish its account after bridge startup.
      if not context then context = vim.deepcopy(store.context) end
      picker.results_title = store.stale and 'Cached destinations - reconnect to open' or 'Destinations'
      picker:refresh(finder(), { reset_prompt = false })
    end
  end
  local unwatch = store.watch(refresh)
  local timer
  if options.tick then timer = vim.uv.new_timer(); timer:start(1000, 1000, vim.schedule_wrap(refresh)) end
  vim.api.nvim_create_autocmd('BufWipeout', { buffer = picker.prompt_bufnr, once = true, callback = function()
    unwatch()
    if timer then timer:stop(); timer:close() end
    vim.schedule(function()
      if options.release then options.release(owner) end
      subscriptions.release(owner)
    end)
  end })
  refresh()
  return picker
end
return M
