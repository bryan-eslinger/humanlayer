local M = { launches = {} }
local function notify(text) vim.notify(text, vim.log.levels.WARN) end
local function ready(context)
  local store = require('humanlayer.store')
  return not store.stale and store.state == 'ready' and vim.deep_equal(context, store.context)
end
local function method(entry, action) return (entry.input.taskId and 'workflow.' or 'tasks.') .. action end
local function text(entry)
  return vim.api.nvim_buf_is_valid(entry.buffer) and table.concat(vim.api.nvim_buf_get_lines(entry.buffer, 0, -1, false), '\n') or entry.draft.text
end
function M.preserve(entry)
  entry.draft.text = text(entry)
  entry.draft.launch = { input = vim.deepcopy(entry.input), state = entry.state, prepared = entry.prepared and { preparationId = entry.prepared.preparationId, taskId = entry.prepared.taskId, sessionId = entry.prepared.sessionId } or nil }
  return require('humanlayer.drafts').save(entry.draft)
end
local function status(entry)
  local labels = { editing = 'Editing', preparing = 'Checking settings', prepared = 'Ready', pending = 'Starting', unknown = 'Unconfirmed launch', rejected = 'Not started', created = 'Started' }
  entry.winbars = entry.winbars or {}
  for _, win in ipairs(vim.fn.win_findbuf(entry.buffer)) do
    if entry.winbars[win] == nil then entry.winbars[win] = vim.wo[win].winbar end
    vim.wo[win].winbar = ('Launch draft | ' .. labels[entry.state] .. ' | :w starts; preserved automatically'):gsub('%%', '%%%%')
  end
end
local function open_created(entry, result)
  local first = not entry.opened_created
  entry.opened_created, entry.state = true, 'created'
  entry.prepared.taskId, entry.prepared.sessionId = result.taskId, result.sessionId
  M.preserve(entry); status(entry)
  require('humanlayer.views').session(result.sessionId)
  if first and entry.on_created then entry.on_created(result) end
end
function M.reconcile(entry)
  if not ready(entry.context) or not entry.prepared or entry.state == 'pending' then return end
  require('humanlayer.bridge').request(method(entry, 'reconcile'), { taskId = entry.prepared.taskId, sessionId = entry.prepared.sessionId }, function(err, result)
    if not ready(entry.context) then return end
    if not err and result.outcome == 'created' then open_created(entry, result)
    else notify('Could not confirm the launch. Your prompt and saved IDs are preserved. Check the task sessions; no launch was retried.') end
  end)
end
function M.send(entry)
  if entry.state ~= 'prepared' or not ready(entry.context) then return end
  entry.state = 'pending'
  if not M.preserve(entry) then entry.state = 'editing'; entry.prepared = nil; status(entry); return end
  status(entry)
  require('humanlayer.bridge').request(method(entry, 'create'), { preparationId = entry.prepared.preparationId }, function(err, result)
    entry.state = not err and result.outcome or 'unknown'
    if not ready(entry.context) then entry.state = 'unknown'; M.preserve(entry); status(entry); return end
    if entry.state == 'created' then open_created(entry, result)
    else
      M.preserve(entry); status(entry)
      notify(entry.state == 'rejected' and 'Could not launch. Your prompt is preserved. Check the settings before writing again.' or 'Could not confirm the launch. Your prompt and saved IDs are preserved. Use :HumanLayerReconcile; do not create a replacement.')
    end
  end)
end
function M.prepare(entry)
  if (entry.state ~= 'editing' and entry.state ~= 'rejected') or not ready(entry.context) then return end
  local prompt = text(entry)
  if not prompt:match('%S') then notify('Enter a prompt before launching'); return end
  if not M.preserve(entry) then return end
  entry.state = 'preparing'; status(entry)
  local context = vim.deepcopy(entry.context)
  require('humanlayer.bridge').request(method(entry, 'prepare'), vim.tbl_extend('force', entry.input, { prompt = prompt }), function(err, result)
    if err or not ready(context) or entry.state ~= 'preparing' then
      entry.state = 'editing'; M.preserve(entry); status(entry)
      notify('Could not prepare the launch. Your prompt is preserved.' .. (err and err.message and '\n' .. err.message or '')); return
    end
    entry.prepared = result
    entry.draft.submitted = prompt
    if result.outcome == 'existing' then open_created(entry, result); return end
    entry.state = 'prepared'
    M.send(entry)
  end)
end
function M.disconnected()
  for _, entry in ipairs(M.launches) do
    if entry.state == 'preparing' or entry.state == 'prepared' then entry.state, entry.prepared = 'editing', nil
    elseif entry.state == 'pending' then entry.state = 'unknown' end
    M.preserve(entry); status(entry)
  end
end
function M.edit(input, context, options)
  context = context or vim.deepcopy(require('humanlayer.store').context)
  if not ready(context) then notify('Reconnect the account that prepared this launch'); return end
  local drafts = require('humanlayer.drafts')
  local record = options and options.record
  local draft = drafts.new(context, 'launches', record)
  if record then input = vim.deepcopy(record.launch.input) end
  local buffer = require('humanlayer.views').buffer('humanlayer://launch/' .. draft.draftId .. (record and '/' .. record.id or ''))
  local entry = { buffer = buffer, input = vim.deepcopy(input), context = context, state = record and record.launch.state or 'editing', prepared = record and record.launch.prepared, draft = draft, restored = record and record.id, on_created = options and options.on_created }
  if entry.state == 'pending' then entry.state = 'unknown' end
  if entry.state == 'preparing' or entry.state == 'prepared' then entry.state, entry.prepared = 'editing', nil end
  table.insert(M.launches, entry)
  vim.bo[buffer].buftype, vim.bo[buffer].filetype, vim.bo[buffer].modifiable = 'acwrite', 'markdown', true
  vim.bo[buffer].modeline = false
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, vim.split(record and record.text or options and options.prompt or '', '\n', { plain = true }))
  vim.bo[buffer].modified = false
  vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerCreate', function() M.prepare(entry) end, {})
  vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerReconcile', function() M.reconcile(entry) end, {})
  vim.api.nvim_create_autocmd('BufWriteCmd', { buffer = buffer, callback = function(args)
    if args.match ~= vim.api.nvim_buf_get_name(buffer) then error('Use :write to start this launch; alternate destinations are disabled.') end
    M.prepare(entry)
  end })
  vim.api.nvim_create_autocmd({ 'FileWriteCmd', 'FileAppendCmd' }, { buffer = buffer, callback = function()
    error('Use :write to start this launch; alternate destinations are disabled.')
  end })
  vim.api.nvim_create_autocmd('BufWinEnter', { buffer = buffer, callback = function() status(entry) end })
  vim.api.nvim_create_autocmd('BufWinLeave', { buffer = buffer, callback = function()
    local win = vim.api.nvim_get_current_win()
    if entry.winbars and entry.winbars[win] ~= nil then vim.wo[win].winbar = entry.winbars[win]; entry.winbars[win] = nil end
  end })
  vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI', 'BufLeave', 'BufWipeout', 'VimLeavePre' }, { buffer = buffer, callback = function() M.preserve(entry) end })
  vim.api.nvim_buf_attach(buffer, false, { on_lines = function() vim.schedule(function() M.preserve(entry) end) end })
  local subscriptions = require('humanlayer.subscriptions')
  subscriptions.acquire('launch:' .. buffer)
  vim.api.nvim_create_autocmd('BufWipeout', { buffer = buffer, once = true, callback = function() subscriptions.release('launch:' .. buffer) end })
  require('humanlayer.views').content(buffer)
  local agents = { claude = 'Claude Code', codelayer = 'Codex', fold = 'Fold' }
  local permissions = { default = 'Manual', accept_edits = 'Auto-accept edits', auto = 'Automatic', bypass = 'Bypass permissions' }
  local store = require('humanlayer.store')
  local host = store.entities['host:' .. input.hostId]
  local project = store.entities['project:' .. (input.projectId or '')]
  local task = store.entities['task:' .. (input.taskId or '')]
  local workflows = { freeform = 'Freeform', rpi = 'RPI / Medium', ['prd-tdd'] = 'PRD / TDD / Large', small = 'Small', exploratory = 'Exploratory' }
  local lines = { 'Launch context', 'Host: ' .. (host and host.name or input.hostId), 'Placement: ' .. (project and project.name or input.directory or task and task.name or input.projectId or 'Unavailable'), 'Workflow: ' .. (workflows[input.preset] or 'Explicit next step'),
    'Agent: ' .. (agents[input.agent] or 'Unavailable'), 'Model: ' .. input.model, 'Effort: ' .. (input.effort or 'Model default'), 'Permissions: ' .. (permissions[input.permissionsMode] or 'Unavailable'),
    'Settings stay fixed in the new session.', ':w starts this launch without another confirmation. Closing creates nothing.', 'Configured project setup commands may run on the selected host.' }
  if input.permissionsMode == 'bypass' or input.preset == 'rpi' or input.preset == 'prd-tdd' or input.preset == 'exploratory' then lines[#lines + 1] = 'Bypass permissions: the agent can edit files, run commands, and call tools without asking.' end
  local ns = vim.api.nvim_create_namespace('humanlayer.launch')
  local virtual = {}; for _, line in ipairs(lines) do virtual[#virtual + 1] = { { line, 'Comment' } } end
  vim.api.nvim_buf_set_extmark(buffer, ns, 0, 0, { virt_lines = virtual, virt_lines_above = true })
  status(entry); M.preserve(entry)
  return entry
end
function M.restore(record)
  for _, entry in ipairs(M.launches) do
    if (entry.restored == record.id or entry.draft.parent == record.id) and vim.deep_equal(entry.context, require('humanlayer.store').context) and vim.api.nvim_buf_is_valid(entry.buffer) then require('humanlayer.views').content(entry.buffer); return entry end
  end
  return M.edit(record.launch.input, nil, { record = record })
end
function M.recover()
  local store = require('humanlayer.store')
  if not ready(store.context) then notify('Reconnect before recovering launch drafts'); return end
  local rows = require('humanlayer.pickers.collections').launch_drafts()
  return require('humanlayer.pickers.common').open({ title = 'Recover launch drafts', entries = function() return rows end, select = function(row) require('humanlayer.pickers.collections').restore(row) end })
end
local function choose(items, title, callback)
  if #items == 0 then notify('No models available on this host. Wait for its model catalog or choose another host.'); return end
  local common = require('humanlayer.pickers.common')
  local rows = {}; for index, item in ipairs(items) do
    local row = common.entry(tostring(index), item.label or item.name or item.identity or tostring(item.id)); row.item = item; rows[#rows + 1] = row
  end
  return common.open({ title = title, entries = function() return rows end, select = function(row) callback(row.item) end })
end
function M.settings(input, options, context, callback)
  local agents = { { id = 'claude', label = 'Claude Code', provider = 'anthropic' }, { id = 'codelayer', label = 'Codex', provider = 'codex' }, { id = 'fold', label = 'Fold', provider = 'codex' } }
  choose(agents, 'Coding agent', function(agent)
    input.agent, input.provider = agent.id, agent.provider
    local models = vim.tbl_filter(function(model) return model.provider == agent.provider end, options.models or {})
    for _, model in ipairs(models) do model.id = model.value end
    choose(models, 'Model on selected host', function(model)
      input.model = model.value
      local efforts = { { id = false, label = 'Model default' } }
      local labels = { low = 'Low', medium = 'Medium', high = 'High', xhigh = 'Extra high', max = 'Maximum', minimal = 'Minimal', none = 'None' }
      for _, effort in ipairs(model.effortLevels or {}) do efforts[#efforts + 1] = { id = effort, label = labels[effort] or 'Host effort: ' .. effort } end
      choose(efforts, 'Effort', function(effort)
        input.effort = effort.id or nil
        local modes = { { id = 'default', label = 'Manual' }, { id = 'accept_edits', label = 'Auto-accept edits' }, { id = 'bypass', label = 'Bypass permissions' } }
        if agent.id == 'claude' and model.supportsAutoMode then table.insert(modes, { id = 'auto', label = 'Automatic' }) end
        if input.preset == 'rpi' or input.preset == 'prd-tdd' or input.preset == 'exploratory' then modes = { { id = 'bypass', label = 'Bypass permissions (required by this workflow)' } } end
        choose(modes, 'Permissions fixed at launch', function(mode)
          if not ready(context) then return end
          input.permissionsMode = mode.id; callback(input)
        end)
      end)
    end)
  end)
end
local function configure(input, options, context, launch)
  choose(options.presets, 'Workflow', function(preset)
    input.preset = preset.id
    vim.ui.input({ prompt = 'Task name: ' }, function(name)
      if not name or not name:match('%S') then return end
      input.name = name
      M.settings(input, options, context, function() M.edit(input, context, launch) end)
    end)
  end)
end
function M.start(hostId, launch)
  local store = require('humanlayer.store')
  if store.stale or store.state ~= 'ready' then notify('Open the task list and connect before creating a task'); return end
  if not hostId then
    return require('humanlayer.pickers.common').open({ title = 'Host for new task', entries = require('humanlayer.pickers.hosts').entries,
      select = function(row) M.start(row.value, launch) end })
  end
  local host = store.entities['host:' .. hostId]
  if not host or not host.online then notify('Connect this host before creating a task'); return end
  local context = vim.deepcopy(store.context)
  local projects = { { id = false, name = 'Existing directory on this host' } }
  for _, entity in pairs(store.entities) do if entity.kind == 'project' then table.insert(projects, entity) end end
  table.sort(projects, function(a, b) return a.name < b.name end)
  if launch then projects = vim.tbl_filter(function(project) return project.id == launch.projectId end, projects) end
  choose(projects, 'Project on ' .. host.name, function(project)
    if not ready(context) then return end
    local input = { hostId = hostId }; if project.id then input.projectId = project.id end
    require('humanlayer.bridge').request('tasks.launchOptions', input, function(err, options)
      if err or not ready(context) then notify('Could not load launch settings. Refresh and check this host.'); return end
      if launch then options.presets = vim.tbl_filter(function(preset) return preset.id == 'freeform' end, options.presets) end
      if project.id then
        choose(options.repositories, 'Default repository (all project repositories are included)', function(repository)
          input.repositoryIdentity = repository.identity; configure(input, options, context, launch)
        end)
      else
        vim.ui.input({ prompt = 'Absolute existing directory on ' .. host.name .. ': ' }, function(directory)
          if directory and directory:match('%S') then input.directory = directory; configure(input, options, context) end
        end)
      end
    end)
  end)
end
return M
