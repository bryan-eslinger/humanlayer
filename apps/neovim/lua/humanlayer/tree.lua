local M = { expanded = {}, rows = {}, namespace = vim.api.nvim_create_namespace('HumanLayerTree') }
local function clean(value) return value:gsub('[%c]', ' ') end
function M.project()
  local rows, groups = {}, {}
  local function row(key, label, kind, id, file) table.insert(rows, { key = key, label = clean(label), kind = kind, id = id, file = file }) end
  row('needs-you', require('humanlayer.needs_you').status(), 'attention')
  for _, entity in pairs(require('humanlayer.store').entities) do
    if entity.kind == 'project' then groups['project:' .. entity.id] = { name = entity.name, tasks = {} } end
  end
  for _, entry in ipairs(require('humanlayer.store').tasks()) do
    local project_id = entry.task.projectId
    if type(project_id) ~= 'string' or not require('humanlayer.store').entities['project:' .. project_id] then project_id = 'other' end
    local key = 'project:' .. project_id
    if not groups[key] then groups[key] = { name = entry.project, tasks = {} } end
    table.insert(groups[key].tasks, entry)
  end
  local keys = vim.tbl_keys(groups)
  table.sort(keys, function(a, b)
    if groups[a].name ~= groups[b].name then return groups[a].name < groups[b].name end
    return a < b
  end)
  for _, key in ipairs(keys) do
    local group = groups[key]
    row(key, (M.expanded[key] and 'v ' or '> ') .. group.name, 'project')
    if M.expanded[key] then
      if key ~= 'project:other' then row(key .. ':orchestrator', '  Project orchestrator', 'orchestrator', key:sub(9)) end
      for _, entry in ipairs(group.tasks) do
        local task = entry.task
        local task_key = 'task:' .. task.id
        row(task_key, '  ' .. (M.expanded[task_key] and 'v ' or '> ') .. task.name .. require('humanlayer.store').signals(entry.unread, entry.attention), 'task', task.id)
        if M.expanded[task_key] then
          for _, name in ipairs({ 'Sessions', 'Artifacts', 'Changes' }) do
            local child_key = task_key .. ':' .. name
            row(child_key, '    ' .. (M.expanded[child_key] and 'v ' or '> ') .. name, name == 'Changes' and 'changes' or (name == 'Artifacts' and 'artifacts' or 'group'), task.id)
            if M.expanded[child_key] then
              if name == 'Sessions' then
                for _, session in ipairs(entry.sessions) do
                  row('session:' .. session.id, '      ' .. session.name .. ' [' .. session.status .. ']' .. require('humanlayer.store').signals(require('humanlayer.unread').sessions[session.id], #require('humanlayer.store').attention(session.id)), 'session', session.id)
                end
                if #entry.sessions == 0 then row(child_key .. ':empty', '      No sessions', 'muted') end
              elseif name == 'Changes' then
                local store = require('humanlayer.store')
                local unavailable = (store.diff_unavailable or {})[task.id]
                local detail = store.diffs[task.id]
                if unavailable then row(child_key .. ':empty', '      ' .. unavailable, 'muted')
                elseif not detail then row(child_key .. ':empty', '      Loading captured changes', 'muted')
                else
                  local files = vim.deepcopy(detail.files)
                  table.sort(files, function(a, b) return a.repoId .. ':' .. a.path < b.repoId .. ':' .. b.path end)
                  for _, file in ipairs(files) do
                    row(child_key .. ':' .. file.id, '      ' .. (file.repoDisplayName or file.repoId) .. ': ' .. (file.prevPath and file.prevPath .. ' -> ' or '') .. file.path .. (file.binary and ' [Binary]' or '') .. (detail.stale and ' [Stale]' or ''), 'diff', task.id, file)
                  end
                  if #files == 0 or detail.availability ~= 'versions' then
                    local messages = { none = 'No captured changes', ['update-required'] = 'Update the host daemon for complete file bodies', error = 'Could not load changes. Run :HumanLayer restart to reconnect.' }
                    row(child_key .. ':empty', '      ' .. (messages[detail.availability] or 'Waiting for captured changes'), 'muted')
                  end
                end
              elseif name == 'Artifacts' then
                local detail = require('humanlayer.store').artifacts[task.id]
                for _, artifact in ipairs(detail and detail.entities or {}) do
                  row(child_key .. ':' .. artifact.id, '      ' .. artifact.fileName .. (detail.stale and ' [Stale]' or ''), 'artifact', task.id, artifact)
                end
                if not detail or #detail.entities == 0 then row(child_key .. ':empty', '      ' .. (detail and not detail.stale and 'No artifacts' or 'Artifact metadata unavailable or loading'), 'muted') end
              else
                local unavailable = name == 'Changes' and (require('humanlayer.store').diff_unavailable or {})[task.id]
                row(child_key .. ':empty', '      ' .. (unavailable or ('Use the HumanLayer app to review ' .. name:lower())), 'muted')
              end
            end
          end
        end
      end
    end
  end
  return rows
end
function M.render()
  if not M.buffer or not vim.api.nvim_buf_is_valid(M.buffer) then return end
  local selected, cursor
  if M.window and vim.api.nvim_win_is_valid(M.window) then
    cursor = vim.api.nvim_win_get_cursor(M.window)
    selected = M.rows[cursor[1] - 2]
  end
  local store = require('humanlayer.store')
  local messages = { ready = 'Connected', connecting = 'Connecting', offline = 'Offline - showing stale data',
    ['auth-required'] = 'Run humanlayer login, then :HumanLayer restart',
    incompatible = 'Rebuild the bridge, then :HumanLayer restart',
    ['configuration-required'] = 'Set environment and endpoints, then :HumanLayer restart' }
  local lines = { 'HumanLayer', messages[store.state] or 'Offline - showing stale data' }
  M.rows = M.project()
  for _, row in ipairs(M.rows) do table.insert(lines, row.label) end
  if #M.rows == 0 then table.insert(lines, store.stale and 'Waiting for your task list' or 'No tasks') end
  require('humanlayer.views').write(M.buffer, lines)
  vim.api.nvim_buf_clear_namespace(M.buffer, M.namespace, 0, -1)
  vim.api.nvim_buf_add_highlight(M.buffer, M.namespace, 'HumanLayerTitle', 0, 0, -1)
  vim.api.nvim_buf_add_highlight(M.buffer, M.namespace, store.stale and 'HumanLayerStale' or 'HumanLayerMuted', 1, 0, -1)
  local groups = { project = 'HumanLayerProject', task = 'HumanLayerTask', session = 'HumanLayerSession' }
  for index, row in ipairs(M.rows) do
    vim.api.nvim_buf_add_highlight(M.buffer, M.namespace, groups[row.kind] or 'HumanLayerMuted', index + 1, 0, -1)
    for pattern, highlight in pairs({ ['%[Unread%]'] = 'HumanLayerUnread', ['%[Needs you: %d+%]'] = 'HumanLayerAttention' }) do
      local first, last = row.label:find(pattern)
      if first then vim.api.nvim_buf_add_highlight(M.buffer, M.namespace, highlight, index + 1, first - 1, last) end
    end
    if selected and row.key == selected.key and M.window and vim.api.nvim_win_is_valid(M.window) then
      vim.api.nvim_win_set_cursor(M.window, { index + 2, cursor[2] })
    end
  end
end
function M.activate()
  local row = M.rows[vim.api.nvim_win_get_cursor(0)[1] - 2]
  if not row then return end
  if row.kind == 'attention' then require('humanlayer.needs_you').open()
  elseif row.kind == 'orchestrator' then require('humanlayer.orchestrator').open(row.id)
  elseif row.kind == 'session' then require('humanlayer.views').session(row.id)
  elseif row.kind == 'diff' then require('humanlayer.diff').open(row.id, row.file)
  elseif row.kind == 'artifact' then require('humanlayer.artifacts').open(row.id, row.file.id)
  elseif row.kind == 'artifacts' then
    M.expanded[row.key] = not M.expanded[row.key]
    if M.expanded[row.key] then require('humanlayer.artifacts').acquire(row.id, 'tree') else require('humanlayer.artifacts').release(row.id, 'tree') end
    M.render()
  elseif row.kind == 'changes' then
    M.expanded[row.key] = not M.expanded[row.key]
    if M.expanded[row.key] and not (require('humanlayer.store').diff_unavailable or {})[row.id] then require('humanlayer.subscriptions').acquire_diff(row.id)
    else require('humanlayer.subscriptions').release_diff(row.id) end
    M.render()
  elseif row.kind ~= 'muted' then M.expanded[row.key] = not M.expanded[row.key]; M.render() end
end
function M.select_task(id)
  local task = require('humanlayer.store').entities['task:' .. id]
  if not task then return end
  local project = type(task.projectId) == 'string' and require('humanlayer.store').entities['project:' .. task.projectId] or nil
  M.expanded['project:' .. (project and task.projectId or 'other')] = true
  M.expanded['task:' .. id] = true
  M.expanded['task:' .. id .. ':Sessions'] = true
  M.open()
  for index, row in ipairs(M.rows) do
    if row.key == 'task:' .. id then vim.api.nvim_win_set_cursor(M.window, { index + 2, 0 }) end
  end
end
function M.open()
  require('humanlayer.highlights')
  if not M.buffer or not vim.api.nvim_buf_is_valid(M.buffer) then
    M.buffer = require('humanlayer.views').buffer('humanlayer://tasks')
    local release = require('humanlayer.store').watch(M.render)
    vim.api.nvim_create_autocmd('BufWipeout', { buffer = M.buffer, once = true, callback = function()
      release()
      require('humanlayer.subscriptions').release('tree')
      for id, entry in pairs(require('humanlayer.subscriptions').diffs) do if entry.tree then require('humanlayer.subscriptions').release_diff(id) end end
      if package.loaded['humanlayer.artifacts'] then for id in pairs(require('humanlayer.artifacts').interests) do require('humanlayer.artifacts').release(id, 'tree') end end
      M.buffer = nil
    end })
    vim.keymap.set('n', '<CR>', M.activate, { buffer = M.buffer, desc = 'Open task or session' })
    require('humanlayer.task_actions').bind(M.buffer, function()
      local row = M.rows[vim.api.nvim_win_get_cursor(0)[1] - 2]
      if not row then return end
      if row.kind == 'session' then
        local session = require('humanlayer.store').entities['session:' .. row.id]
        return session and session.taskId, row.id
      end
      if row.kind == 'task' then return row.id end
    end)
  end
  if not M.window or not vim.api.nvim_win_is_valid(M.window) then
    vim.cmd('topleft vsplit')
    M.window = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(M.window, M.buffer)
    vim.api.nvim_win_set_width(M.window, require('humanlayer.config').values.width)
    vim.wo[M.window].number = false
    vim.wo[M.window].relativenumber = false
    vim.wo[M.window].wrap = false
    vim.wo[M.window].winfixwidth = true
  end
  require('humanlayer.subscriptions').acquire('tree')
  M.render()
end
function M.toggle()
  if M.window and vim.api.nvim_win_is_valid(M.window) then
    if #vim.api.nvim_tabpage_list_wins(0) > 1 then vim.api.nvim_win_close(M.window, false) end
    M.window = nil
  else M.open() end
end
return M
