local M = { serial = 0, active = {} }
local function warn(text) vim.notify(text, vim.log.levels.WARN) end
function M.case_sensitive(text)
  return not vim.o.ignorecase or (vim.o.smartcase and vim.fn.tolower(text) ~= text)
end
local function byte_position(text, byte)
  local prefix = text:sub(1, byte)
  local _, count = prefix:gsub('\n', '')
  local last = prefix:match('.*\n()') or 1
  return { count + 1, #prefix - last + 1 }
end
function M.open_hit(hit, mode)
  local target, store = hit.target, require('humanlayer.store')
  local context, epoch = vim.deepcopy(store.context), require('humanlayer.subscriptions').epoch
  if target.kind == 'event' then
    local buf = require('humanlayer.views').session(target.sessionId, mode)
    if not buf then return end
    local win = vim.api.nvim_get_current_win()
    local unwatch, done
    local function resolve()
      if done then return end
      if not vim.deep_equal(context, store.context) or epoch ~= require('humanlayer.subscriptions').epoch or not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= buf then done = true; if unwatch then unwatch() end; return end
      require('humanlayer.conversation').render(target.sessionId)
      local projection = require('humanlayer.transcript_view').projections[buf]
      local position = projection and require('humanlayer.transcript').resolve(projection, target.eventId, target.field, target.startByte)
      if position then
        done = true
        if unwatch then unwatch() end
        vim.api.nvim_win_call(win, function() vim.api.nvim_win_set_cursor(win, position); vim.cmd('normal! zv') end)
      end
    end
    unwatch = store.watch(function() vim.schedule(resolve) end)
    resolve()
    vim.defer_fn(function() if not done then done = true; unwatch(); warn('Could not locate this event in refreshed history. Search again after loading finishes.') end end, 20000)
    return
  end
  require('humanlayer.bridge').request('search.open', target, function(err, capture)
    if err or not vim.deep_equal(context, store.context) or epoch ~= require('humanlayer.subscriptions').epoch then warn('Could not open this capture. Reconnect and search again.'); return end
    if target.kind == 'artifact' then
      require('humanlayer.artifacts').retained(capture, mode)
      local position = byte_position(capture.content, capture.displayByte)
      vim.api.nvim_win_set_cursor(0, position)
      vim.cmd('normal! zv')
    else
      local view = require('humanlayer.diff').retained(capture, capture.handle)
      local buf = view.buffers[target.side == 'old' and 1 or 2]
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(view.tab)) do
        if vim.api.nvim_win_get_buf(win) == buf then
          vim.api.nvim_set_current_win(win)
          vim.api.nvim_win_set_cursor(win, { math.min(target.line, vim.api.nvim_buf_line_count(buf)), 0 })
          vim.cmd('normal! zv')
          break
        end
      end
    end
  end)
end
function M.event(event)
  local entry = M.active[event.owner]
  if not entry or event.generation ~= entry.generation or event.seq <= entry.seq then return end
  if not vim.deep_equal(entry.context, require('humanlayer.store').context) or entry.epoch ~= require('humanlayer.subscriptions').epoch then return end
  if event.seq ~= entry.seq + 1 then entry.coverage = 'unavailable'; entry.detail = 'Search results are incomplete. Change the query to retry.'
  else
    entry.seq, entry.coverage, entry.detail = event.seq, event.coverage, event.detail
    for _, hit in ipairs(event.hits or {}) do entry.hits[#entry.hits + 1] = hit end
  end
  entry.refresh()
end
local function current_task()
  local store = require('humanlayer.store')
  local session = store.entities['session:' .. (vim.b.humanlayer_session or '')]
  local artifact, comparison = vim.b.humanlayer_artifact, vim.b.humanlayer_comparison
  return session and session.taskId or artifact and artifact.taskId or comparison and comparison.taskId
end
function M.open(source, taskId, scope)
  taskId = taskId or current_task()
  if not source then
    return require('humanlayer.pickers.common').open({ title = 'Search content', entries = function()
      local common = require('humanlayer.pickers.common')
      return { common.entry('conversation', 'Search conversations'), common.entry('artifacts', 'Search artifacts'), common.entry('code', 'Search captured changed files') }
    end, select = function(row) M.open(row.value, taskId, scope) end })
  end
  taskId = taskId or current_task()
  if not taskId and scope ~= 'accessible' then
    return require('humanlayer.pickers.common').open({ title = 'Choose task to search', entries = require('humanlayer.pickers.tasks').entries, select = function(row) M.open(source, row.value, 'task') end })
  end
  local store, bridge, subscriptions = require('humanlayer.store'), require('humanlayer.bridge'), require('humanlayer.subscriptions')
  M.serial = M.serial + 1
  local owner = 'content:' .. M.serial
  subscriptions.acquire(owner)
  local entry = { generation = 0, seq = 0, hits = {}, coverage = 'complete', detail = 'Enter literal text to search', scope = scope or 'task', context = vim.deepcopy(store.context), epoch = subscriptions.epoch }
  M.active[owner] = entry
  local finders, actions, state = require('telescope.finders'), require('telescope.actions'), require('telescope.actions.state')
  local picker, timer, last_text
  local function finder()
    return finders.new_table({ results = entry.hits, entry_maker = function(hit)
      local target = hit.target
      local label = hit.label or (target.sessionId .. ' / ' .. target.field)
      local display = ('[' .. hit.origin .. '] ' .. label .. ' | ' .. hit.excerpt):gsub('[%c]', ' ')
      return { value = hit, display = display, ordinal = display }
    end })
  end
  entry.refresh = function()
    if not picker or not vim.api.nvim_buf_is_valid(picker.prompt_bufnr) then return end
    picker.results_title = entry.scope .. ' / ' .. source .. ' / ' .. entry.coverage .. ' / ' .. (entry.caseSensitive and 'case sensitive' or 'ignore case')
    picker.prompt_title = entry.detail .. ' | Ctrl-A: task / accessible scope'
    picker:refresh(finder(), { reset_prompt = false })
  end
  local function query(text, force)
    if last_text == text and not force then return end
    last_text = text
    entry.generation, entry.seq, entry.hits = entry.generation + 1, 0, {}
    entry.caseSensitive = M.case_sensitive(text)
    entry.context, entry.epoch = vim.deepcopy(store.context), subscriptions.epoch
    entry.coverage, entry.detail = text == '' and 'complete' or 'loading', text == '' and 'Enter literal text to search' or 'Searching selected content'
    bridge.request('search.cancel', { owner = owner }, function() end)
    if timer then timer:stop(); timer:close() end
    entry.refresh()
    local generation = entry.generation
    timer = vim.uv.new_timer()
    timer:start(150, 0, vim.schedule_wrap(function()
      if M.active[owner] ~= entry or generation ~= entry.generation then return end
      if store.state ~= 'ready' or store.stale then entry.coverage, entry.detail = 'unavailable', 'Reconnect before searching content'; entry.refresh(); return end
      bridge.request('search.start', { owner = owner, generation = generation, source = source, scope = entry.scope, taskId = taskId, text = text, caseSensitive = entry.caseSensitive }, function(err)
        if err and M.active[owner] == entry and generation == entry.generation then entry.coverage, entry.detail = 'unavailable', 'Could not search content. Update the backend and bridge, then reconnect.'; entry.refresh() end
      end)
    end))
  end
  picker = require('telescope.pickers').new({}, {
    prompt_title = 'Search literal text | Ctrl-A: task / accessible scope',
    finder = finder(), sorter = require('telescope.sorters').empty(),
    previewer = require('telescope.previewers').new_buffer_previewer({ title = 'Source match', define_preview = function(self, row)
      local hit = row.value
      local lines = { entry.scope .. ' / ' .. source .. ' / ' .. entry.coverage, entry.detail }
      vim.list_extend(lines, vim.split(vim.inspect(hit.target), '\n', { plain = true }))
      lines[#lines + 1] = ''
      vim.list_extend(lines, vim.split(hit.excerpt, '\n', { plain = true }))
      vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, lines)
    end }),
    on_input_filter_cb = function(text) vim.schedule(function() if M.active[owner] == entry then query(text) end end); return { prompt = text } end,
    attach_mappings = function(buffer, map)
      local function select(mode)
        local row = state.get_selected_entry()
        if not row then return end
        if store.state ~= 'ready' or store.stale or not vim.deep_equal(entry.context, store.context) or entry.epoch ~= subscriptions.epoch then warn('Reconnect and search again before opening a result.'); return end
        local hit = row.value
        actions.close(buffer)
        M.open_hit(hit, mode)
      end
      actions.select_default:replace(function() select() end)
      actions.select_horizontal:replace(function() select('horizontal') end)
      actions.select_vertical:replace(function() select('vertical') end)
      actions.select_tab:replace(function() select('tab') end)
      for _, mode in ipairs({ 'i', 'n' }) do map(mode, '<C-a>', function()
        if not taskId then warn('Choose a task to narrow this search.'); return end
        entry.scope = entry.scope == 'task' and 'accessible' or 'task'
        query(picker:_get_prompt(), true)
      end) end
      return true
    end,
  })
  entry.picker = picker
  picker:find()
  vim.api.nvim_create_autocmd('BufWipeout', { buffer = picker.prompt_bufnr, once = true, callback = function()
    M.active[owner] = nil
    if timer then timer:stop(); timer:close() end
    bridge.request('search.cancel', { owner = owner }, function() end)
    vim.schedule(function() subscriptions.release(owner) end)
  end })
  query('')
  return picker
end
return M
