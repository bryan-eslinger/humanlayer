local M = { views = {} }
local labels = {
  none = 'No captured changes. Retained comparisons are historical.',
  ['update-required'] = 'Update the host daemon to capture complete file bodies.',
  binary = 'Binary content is unavailable for text review.',
  ['too-large'] = 'This file is too large for captured text review.',
  waiting = 'Waiting for both captured sides. The previous complete comparison is retained.',
  error = 'Could not load captured changes. Run :HumanLayer restart to reconnect.',
  offline = 'Disconnected. Retained comparisons are stale.',
}
local function safe(view)
  for _, buffer in ipairs(view.buffers or {}) do
    if not vim.api.nvim_buf_is_valid(buffer) or vim.bo[buffer].modified or vim.bo[buffer].modifiable then return false end
  end
  return true
end
local function buffer_hash(buffer)
  return vim.fn.sha256(vim.json.encode({ vim.api.nvim_buf_get_lines(buffer, 0, -1, false), vim.bo[buffer].endofline, vim.bo[buffer].bomb, vim.bo[buffer].fileformat }))
end
local function read_capture(view, buffer, path, side)
  -- Reload can retain the old fileformat even when the new body uses different line endings.
  -- Capture raw bytes at the read event, never at a later stream notification or checktime prompt.
  vim.b[buffer].humanlayer_loaded_hash = vim.fn.sha256(table.concat(vim.fn.readfile(path, 'b'), '\n'))
  vim.b[buffer].humanlayer_loaded_buffer_hash = buffer_hash(buffer)
  local loaded
  for _, comparison in ipairs(view.history or {}) do
    if comparison[side .. 'Hash'] == vim.b[buffer].humanlayer_loaded_hash then loaded = comparison; break end
  end
  vim.b[buffer].humanlayer_read_comparison = loaded
end
function M.associate(view, buffer, side)
  if not vim.api.nvim_buf_is_valid(buffer) then return end
  local loaded
  if not vim.bo[buffer].modified and vim.b[buffer].humanlayer_loaded_buffer_hash == buffer_hash(buffer) then
    loaded = vim.b[buffer].humanlayer_read_comparison
  end
  vim.b[buffer].humanlayer_comparison = loaded
  vim.b[buffer].humanlayer_side = side
  local waiting = loaded and view.displayed and loaded.handle ~= view.displayed
  vim.b[buffer].humanlayer_diff_status = waiting and 'Reload pending. This buffer still shows its previously loaded comparison.' or view.status
end
function M.loaded(view)
  if not view.buffers then return nil end
  for index, buf in ipairs(view.buffers) do
    if not vim.api.nvim_buf_is_valid(buf) then return nil end
    M.associate(view, buf, index == 1 and 'old' or 'new')
  end
  local old = vim.b[view.buffers[1]].humanlayer_comparison
  local new = vim.b[view.buffers[2]].humanlayer_comparison
  if old and new and old.handle == new.handle and not vim.bo[view.buffers[1]].modified and not vim.bo[view.buffers[2]].modified then return old end
end
local function open_windows(view)
  if not view.buffers then return end
  for _, buf in ipairs(view.buffers) do
    if not vim.api.nvim_buf_is_valid(buf) then vim.notify('Wipe the remaining review buffer, then reopen this file.', vim.log.levels.WARN); return end
  end
  -- A review tab contains only its two windows; existing splits remain untouched.
  if view.tab and vim.api.nvim_tabpage_is_valid(view.tab) then
    vim.api.nvim_set_current_tabpage(view.tab)
    local visible = {}
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(view.tab)) do visible[vim.api.nvim_win_get_buf(win)] = true end
    if visible[view.buffers[1]] and visible[view.buffers[2]] then return end
    if view.windows_ready then vim.cmd('tabnew'); view.tab = vim.api.nvim_get_current_tabpage() end
  else vim.cmd('tabnew'); view.tab = vim.api.nvim_get_current_tabpage() end
  vim.api.nvim_win_set_buf(0, view.buffers[1])
  vim.cmd('diffthis')
  vim.wo.winbar = "Captured base | %{get(b:, 'humanlayer_diff_status', '')}"
  vim.cmd('rightbelow vsplit')
  vim.api.nvim_win_set_buf(0, view.buffers[2])
  vim.cmd('diffthis')
  vim.wo.winbar = "Captured task version | %{get(b:, 'humanlayer_diff_status', '')}"
  view.windows_ready = true
end
local function buffer(view, path, side)
  local buf = vim.fn.bufadd(path)
  vim.bo[buf].swapfile = false
  vim.bo[buf].undofile = false
  vim.bo[buf].modeline = false
  vim.bo[buf].bufhidden = 'hide'
  vim.bo[buf].buftype = ''
  vim.bo[buf].fileencoding = 'utf-8'
  vim.bo[buf].readonly = true
  vim.api.nvim_buf_call(buf, function() vim.cmd('noautocmd call bufload(' .. buf .. ')') end)
  vim.bo[buf].readonly = true
  vim.bo[buf].modifiable = false
  read_capture(view, buf, path, side)
  -- Filename-only detection avoids reading repository config, modelines, or executing captured code.
  local filetype = vim.filetype.match({ filename = side == 'old' and view.previous_path or view.path })
  if filetype then vim.bo[buf].filetype = filetype end
  vim.api.nvim_create_autocmd('BufReadPost', { buffer = buf, callback = function()
    read_capture(view, buf, path, side)
    M.associate(view, buf, side)
  end })
  vim.api.nvim_create_autocmd({ 'FileChangedShellPost', 'TextChanged', 'TextChangedI' }, { buffer = buf, callback = function() M.associate(view, buf, side) end })
  vim.api.nvim_buf_create_user_command(buf, 'HumanLayerDiffRefresh', function() M.refresh(view) end, {})
  vim.api.nvim_buf_create_user_command(buf, 'HumanLayerComment', function(args) require('humanlayer.comments').open(view, buf, args.line1, args.line2) end, { range = true })
  vim.keymap.set('n', 'c', function() local line = vim.api.nvim_win_get_cursor(0)[1]; require('humanlayer.comments').open(view, buf, line, line) end, { buffer = buf, desc = 'Comment on captured line' })
  vim.keymap.set('x', 'c', ":HumanLayerComment<CR>", { buffer = buf, desc = 'Comment on captured selection' })
  require('humanlayer.review').bind(buf, view.taskId)
  require('humanlayer.links').bind(buf, function() return view.taskId end)
  vim.api.nvim_create_autocmd({ 'BufWriteCmd', 'FileWriteCmd', 'FileAppendCmd' }, { buffer = buf, callback = function()
    error('Captured review copies cannot be written. Save local edits elsewhere before refreshing.')
  end })
  vim.api.nvim_create_autocmd('BufWipeout', { buffer = buf, once = true, callback = function()
    vim.schedule(function()
      local retained = false
      for _, candidate in ipairs(view.buffers or {}) do if vim.api.nvim_buf_is_valid(candidate) then retained = true end end
      if not retained and M.views[view.id] == view then
        M.views[view.id] = nil
        require('humanlayer.subscriptions').release_diff_view(view.taskId, view.id)
      end
    end)
  end })
  return buf
end
function M.refresh(view)
  local comparison = view.latest
  if not comparison or view.pending or view.historical then return end
  if not safe(view) then view.status = 'Local edits retained. Resolve edits and restore nomodifiable, then :HumanLayerDiffRefresh.'; return end
  if view.displayed == comparison.handle then return end
  view.pending = true
  local epoch = require('humanlayer.subscriptions').epoch
  require('humanlayer.bridge').request('diff.display', { taskId = view.taskId, viewId = view.id, handle = comparison.handle }, function(err, result)
    view.pending = false
    if err or epoch ~= require('humanlayer.subscriptions').epoch or M.views[view.id] ~= view or view.historical then return end
    if not safe(view) then view.status = 'Local edits retained. Make both review buffers unmodified and nomodifiable, then run :HumanLayerDiffRefresh.'; return end
    view.history = view.history or {}
    table.insert(view.history, 1, comparison)
    if not view.buffers then
      view.paths = { result.oldPath, result.newPath }
      view.previous_path = comparison.prevPath or comparison.path
      view.buffers = { buffer(view, result.oldPath, 'old'), buffer(view, result.newPath, 'new') }
      view.displayed = comparison.handle
      M.associate(view, view.buffers[1], 'old'); M.associate(view, view.buffers[2], 'new')
      open_windows(view)
    else
      -- Install staged files only after rechecking edit protection on Neovim's main loop.
      for index, path in ipairs({ result.oldPath, result.newPath }) do
        if path ~= view.paths[index] then
          -- Neovim tolerates a one-second mtime difference on Linux/FAT filesystems.
          local previous = assert(vim.uv.fs_stat(view.paths[index]))
          local timestamp = math.max(os.time(), previous.mtime.sec + 2)
          assert(vim.uv.fs_utime(path, timestamp, timestamp))
          assert(vim.uv.fs_rename(path, view.paths[index]))
        end
      end
      view.displayed = comparison.handle
      vim.schedule(function()
        for _, buf in ipairs(view.buffers) do
          if vim.api.nvim_buf_is_valid(buf) then vim.api.nvim_buf_call(buf, function() vim.cmd('checktime ' .. buf) end) end
        end
      end)
    end
    if view.latest and view.latest.handle ~= comparison.handle then view.status = 'New capture available; :HumanLayerDiffRefresh loads it explicitly.' end
  end)
end
function M.update(event)
  local view = M.views[event.viewId]
  if not view then return end
  if view.historical then return end
  view.status = labels[event.availability] or 'Captured cumulative comparison; not an atomic task revision'
  if view.status_buffer and vim.api.nvim_buf_is_valid(view.status_buffer) then
    require('humanlayer.views').write(view.status_buffer, { view.path, view.status, 'Review copies are not remote workspace files.' })
  end
  if event.availability == 'ready' and type(event.comparison) == 'table' then
    view.latest = event.comparison
    if not view.buffers then M.refresh(view)
    elseif view.displayed ~= view.latest.handle then view.status = 'New capture available; :HumanLayerDiffRefresh loads it explicitly.' end
  end
  for _, buf in ipairs(view.buffers or {}) do
    if vim.api.nvim_buf_is_valid(buf) then M.associate(view, buf, buf == view.buffers[1] and 'old' or 'new') end
  end
end
function M.open(taskId, file)
  local id = vim.fn.sha256(vim.json.encode({ require('humanlayer.store').context, taskId, file.repoId, file.prevPath or file.path }))
  local view = M.views[id]
  if view then open_windows(view); return view end
  view = { id = id, taskId = taskId, repoId = file.repoId, path = file.path }
  M.views[id] = view
  view.status_buffer = require('humanlayer.views').buffer('humanlayer://diff/' .. id)
  require('humanlayer.views').write(view.status_buffer, { file.path, 'Loading captured comparison', 'Review copies are not remote workspace files.' })
  vim.cmd('tabnew')
  view.tab = vim.api.nvim_get_current_tabpage()
  vim.api.nvim_win_set_buf(0, view.status_buffer)
  vim.api.nvim_create_autocmd('BufWipeout', { buffer = view.status_buffer, once = true, callback = function()
    if not view.buffers and M.views[id] == view then M.views[id] = nil; require('humanlayer.subscriptions').release_diff_view(taskId, id) end
  end })
  require('humanlayer.subscriptions').acquire_diff_view(taskId, id)
  return view
end
function M.invalidate(taskId)
  for _, view in pairs(M.views) do
    if view.taskId == taskId then
      view.historical, view.status = true, 'Historical snapshot. Backend diff streams may have been deleted.'
      for _, buf in ipairs(view.buffers or {}) do if vim.api.nvim_buf_is_valid(buf) then vim.b[buf].humanlayer_diff_status = view.status end end
    end
  end
end
function M.disconnected()
  for _, view in pairs(M.views) do
    view.pending, view.status = false, labels.offline
    for _, buf in ipairs(view.buffers or {}) do if vim.api.nvim_buf_is_valid(buf) then vim.b[buf].humanlayer_diff_status = view.status end end
  end
end
function M.reset()
  for _, view in pairs(M.views) do
    M.invalidate(view.taskId)
  end
  M.views = {}
end
function M.retained(comparison, id)
  local view = { id = 'retained:' .. id, taskId = comparison.taskId, path = comparison.path, previous_path = comparison.prevPath or comparison.path, history = { comparison }, displayed = comparison.handle, historical = true, status = 'Historical captured code; not a current remote comparison' }
  view.buffers = { buffer(view, comparison.oldPath, 'old'), buffer(view, comparison.newPath, 'new') }
  M.associate(view, view.buffers[1], 'old'); M.associate(view, view.buffers[2], 'new')
  open_windows(view)
  return view
end
return M
