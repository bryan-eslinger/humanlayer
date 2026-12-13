local M = { buffers = {}, lines = {}, rows = {}, expanded = {}, details = {} }
local function safe(text) return (text:gsub('\r', ''):gsub('[%z\1-\8\11\12\14-\31\127]', '?')) end
local function append(lines, text)
  for _, line in ipairs(vim.split(safe(text), '\n', { plain = true })) do table.insert(lines, line) end
end
function M.render(id)
  local buffer = M.buffers[id]
  if not buffer or not vim.api.nvim_buf_is_valid(buffer) then return end
  local store = require('humanlayer.store')
  local detail = store.conversations[id] or { entities = {}, stale = true }
  local session = store.entities['session:' .. id]
  local lines = { session and safe(session.name) or 'Session', detail.stale and 'Offline - showing stale data' or ('Connected' .. (session and ' - ' .. session.status or '')),
    'c: compose | r: requests | Enter: tool details', '' }
  for _, request in ipairs(store.attention(id)) do table.insert(lines, 'Needs you: ' .. safe(request.name)) end
  table.insert(lines, '')
  local entities, rows = {}, {}
  for _, entity in pairs(detail.entities) do table.insert(entities, entity) end
  table.sort(entities, function(a, b) if a.order ~= b.order then return a.order < b.order end return a.id < b.id end)
  for _, entity in ipairs(entities) do
    local first = #lines + 1
    if entity.kind == 'tool' or entity.speaker == 'Tool result' then
      table.insert(lines, (M.expanded[id .. ':' .. entity.id] and '[-] ' or '[+] ') .. safe(entity.text) .. (entity.status and ' - ' .. entity.status or ''))
      local tool = M.details[id .. ':' .. entity.id]
      if M.expanded[id .. ':' .. entity.id] and tool then
        append(lines, 'Input:\n' .. tool.input .. '\nResult:\n' .. tool.result)
        if tool.error ~= '' then append(lines, 'Reported error:\n' .. tool.error) end
      end
    else append(lines, entity.speaker .. ':\n' .. entity.text) end
    for row = first, #lines do rows[row] = entity.id end
    table.insert(lines, '')
  end
  local old = M.lines[id] or {}
  local prefix = 0
  while prefix < #old and prefix < #lines and old[prefix + 1] == lines[prefix + 1] do prefix = prefix + 1 end
  local suffix = 0
  while suffix < #old - prefix and suffix < #lines - prefix and old[#old - suffix] == lines[#lines - suffix] do suffix = suffix + 1 end
  if prefix < #old or prefix < #lines then
    local views = {}
    for _, win in ipairs(vim.fn.win_findbuf(buffer)) do
      vim.api.nvim_win_call(win, function()
        local view = vim.fn.winsaveview()
        views[win] = { view = view, entity = (M.rows[id] or {})[view.lnum], offset = 0 }
        local start = view.lnum
        while start > 1 and (M.rows[id] or {})[start - 1] == views[win].entity do start = start - 1 end
        views[win].offset = view.lnum - start
      end)
    end
    vim.bo[buffer].modifiable = true
    vim.api.nvim_buf_set_lines(buffer, prefix, #old == 0 and -1 or #old - suffix, false, vim.list_slice(lines, prefix + 1, #lines - suffix))
    vim.bo[buffer].modifiable = false
    for win, saved in pairs(views) do
      for row = 1, #lines do
        local entity = rows[row]
        if saved.entity and entity == saved.entity then
          local delta = row + saved.offset - saved.view.lnum
          saved.view.lnum = row + saved.offset
          saved.view.topline = math.max(1, saved.view.topline + delta)
          break
        end
      end
      vim.api.nvim_win_call(win, function() vim.fn.winrestview(saved.view) end)
    end
  end
  M.lines[id], M.rows[id] = lines, rows
end
function M.expand(id)
  local buffer = M.buffers[id]
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local entityId = (M.rows[id] or {})[row]
  if not entityId then return end
  local entity = require('humanlayer.store').conversations[id].entities[entityId]
  if entity.kind ~= 'tool' and entity.speaker ~= 'Tool result' then return end
  local key = id .. ':' .. entityId
  if M.expanded[key] then M.expanded[key] = nil; M.render(id); return end
  require('humanlayer.bridge').request('session.toolDetail', { sessionId = id, entityId = entityId }, function(err, result)
    if err or not vim.api.nvim_buf_is_valid(buffer) then return end
    M.details[key], M.expanded[key] = result, true
    M.render(id)
  end)
end
function M.invalidate(id, entityId)
  local key = id .. ':' .. entityId
  M.details[key] = nil
  if M.expanded[key] then
    M.expanded[key] = nil
    -- Re-fetch only details the user had expanded, never all tool bodies.
    require('humanlayer.bridge').request('session.toolDetail', { sessionId = id, entityId = entityId }, function(err, result)
      if not err then M.details[key], M.expanded[key] = result, true; M.render(id) end
    end)
  end
end
function M.snapshot(id)
  local detail = require('humanlayer.store').conversations[id]
  for key in pairs(M.details) do
    if key:sub(1, #id + 1) == id .. ':' then M.details[key], M.expanded[key] = nil, nil end
  end
  if detail then M.render(id) end
end
function M.open(id)
  local buffer = M.buffers[id]
  if not buffer or not vim.api.nvim_buf_is_valid(buffer) then
    buffer = require('humanlayer.views').buffer('humanlayer://session/' .. id)
    M.buffers[id] = buffer
    local release = require('humanlayer.store').watch(function() M.render(id) end)
    require('humanlayer.subscriptions').acquire('session:' .. buffer)
    require('humanlayer.subscriptions').acquire_session(id, 'transcript:' .. buffer)
    vim.keymap.set('n', 'c', function() require('humanlayer.composer').open(id) end, { buffer = buffer, desc = 'Compose prompt' })
    vim.keymap.set('n', 'r', function() require('humanlayer.requests').choose(id) end, { buffer = buffer, desc = 'Inspect pending requests' })
    vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerRequests', function() require('humanlayer.requests').choose(id) end, {})
    require('humanlayer.task_actions').bind(buffer, function()
      local session = require('humanlayer.store').entities['session:' .. id]
      return session and session.taskId, id
    end)
    vim.api.nvim_create_autocmd({ 'BufWinEnter', 'BufEnter' }, { buffer = buffer, callback = function() require('humanlayer.unread').view(id) end })
    vim.keymap.set('n', '<CR>', function() M.expand(id) end, { buffer = buffer, desc = 'Toggle tool details' })
    vim.api.nvim_create_autocmd('BufWipeout', { buffer = buffer, once = true, callback = function()
      release()
      M.buffers[id], M.lines[id], M.rows[id] = nil, nil, nil
      require('humanlayer.subscriptions').release_session(id, 'transcript:' .. buffer)
      require('humanlayer.subscriptions').release('session:' .. buffer)
    end })
  end
  M.render(id)
  require('humanlayer.views').content(buffer)
  require('humanlayer.unread').view(id)
  return buffer
end
return M
