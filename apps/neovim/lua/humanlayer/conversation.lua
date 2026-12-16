local M = { buffers = {}, lines = {}, rows = {}, pending = {} }
function M.schedule(id)
  if M.pending[id] then return end
  M.pending[id] = true
  vim.schedule(function()
    if not M.pending[id] then return end
    M.pending[id] = nil
    M.render(id)
  end)
end
function M.render(id)
  local buffer = M.buffers[id]
  if not buffer or not vim.api.nvim_buf_is_valid(buffer) then return end
  local store = require('humanlayer.store')
  local detail = store.conversations[id] or { entities = {}, stale = true, loading = true }
  local p = require('humanlayer.transcript').project(detail)
  local session = store.entities['session:' .. id]
  local header = { session and session.name:gsub('[%c]', ' ') or 'Session', detail.stale and 'Offline - showing stale data' or 'Connected',
    detail.loading and 'Loading conversation - search coverage is incomplete' or 'Complete saved history',
    'c: compose | r: requests | gq: queue (' .. (session and session.queuedCount or '?') .. ') | :HumanLayer workflow: next step | [m / ]m: messages | zo / zc: activity | gs: source', '' }
  if detail.coverage then
    header[3] = detail.coverage.history == 'complete' and 'Complete saved history' or detail.coverage.history == 'loading' and 'Loading conversation - search coverage is incomplete' or 'Could not refresh saved history. Cached text remains available.'
    header[3] = header[3] .. (detail.coverage.live == 'ready' and ' | Live updates' or ' | Live updates unavailable - saved history refreshes independently')
  end
  for _, event in pairs(detail.entities) do
    if event.state == 'partial' then header[3] = header[3] .. ' | Incomplete output retained'; break end
  end
  for _, request in ipairs(store.attention(id)) do header[#header + 1] = 'Needs you: ' .. request.name:gsub('[%c]', ' ') end
  header[2] = header[2] .. ' | ' .. require('humanlayer.needs_you').status()
  local n = #header
  for i = #header, 1, -1 do table.insert(p.lines, 1, header[i]) end
  local rows = {}
  for row, event in pairs(p.rows) do rows[row + n] = event end
  p.rows = rows
  local depths = {}
  for row, depth in pairs(p.depths) do depths[row + n] = depth end
  p.depths = depths
  for _, fold in ipairs(p.folds) do fold.first, fold.last = fold.first + n, fold.last + n end
  for i, row in ipairs(p.message_starts) do p.message_starts[i] = row + n end
  for event, row in pairs(p.starts) do p.starts[event] = row + n end
  for _, fields in pairs(p.locations) do for _, locations in pairs(fields) do for _, location in ipairs(locations) do location.row = location.row + n end end end
  require('humanlayer.transcript_view').apply(buffer, p)
  M.lines[id], M.rows[id] = p.lines, p.rows
end
function M.open(id, display)
  local buffer = M.buffers[id]
  if not buffer or not vim.api.nvim_buf_is_valid(buffer) then
    local ok, err = pcall(require('humanlayer.markdown').check)
    if not ok then vim.notify(tostring(err), vim.log.levels.ERROR); return end
    buffer = require('humanlayer.views').buffer('humanlayer://session/' .. id)
    M.buffers[id] = buffer
    vim.bo[buffer].modeline = false
    require('humanlayer.markdown').attach(buffer)
    local release = require('humanlayer.store').watch(function() M.schedule(id) end)
    require('humanlayer.subscriptions').acquire('session:' .. buffer)
    require('humanlayer.subscriptions').acquire_session(id, 'transcript:' .. buffer)
    local actions = {
      compose = { function() require('humanlayer.composer').open(id) end, 'Compose prompt' },
      requests = { function() require('humanlayer.requests').choose(id) end, 'Inspect pending requests' },
      queue = { function() require('humanlayer.queue_view').open(id) end, 'Edit queued messages' },
      previous_message = { function() require('humanlayer.transcript_view').motion(buffer, -1) end, 'Previous message' },
      next_message = { function() require('humanlayer.transcript_view').motion(buffer, 1) end, 'Next message' },
      source = { function() require('humanlayer.markdown').toggle(buffer) end, 'Toggle Markdown source' },
      stop = { function() require('humanlayer.composer').stop(id) end, 'Stop agent without sending' },
    }
    for name, action in pairs(actions) do
      local key = require('humanlayer.config').values.transcriptMappings[name]
      if key and key ~= '' then vim.keymap.set('n', key, action[1], { buffer = buffer, desc = action[2] }) end
    end
    vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerSource', actions.source[1], {})
    vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerRequests', actions.requests[1], {})
    vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerQueue', actions.queue[1], {})
    vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerQueueDrafts', function() require('humanlayer.queue_view').recover(id) end, {})
    vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerRequestDrafts', function() require('humanlayer.requests').recover(id) end, {})
    vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerStop', actions.stop[1], {})
    require('humanlayer.task_actions').bind(buffer, function()
      local session = require('humanlayer.store').entities['session:' .. id]
      return session and session.taskId, id
    end)
    require('humanlayer.links').bind(buffer, function()
      local session = require('humanlayer.store').entities['session:' .. id]
      return session and session.taskId
    end)
    vim.api.nvim_create_autocmd({ 'BufWinEnter', 'BufEnter' }, { buffer = buffer, callback = function()
      require('humanlayer.unread').view(id)
      M.render(id)
    end })
    vim.api.nvim_create_autocmd('BufWipeout', { buffer = buffer, once = true, callback = function()
      release()
      M.buffers[id], M.lines[id], M.rows[id] = nil, nil, nil
      M.pending[id] = nil
      require('humanlayer.transcript_view').projections[buffer] = nil
      require('humanlayer.subscriptions').release_session(id, 'transcript:' .. buffer)
      require('humanlayer.subscriptions').release('session:' .. buffer)
    end })
  end
  M.render(id)
  if display == false then return buffer end
  return require('humanlayer.views').session(id)
end
return M
