local M = { launches = {} }
local function notify(text) vim.notify(text, vim.log.levels.WARN) end
local function ready(context)
  local store = require('humanlayer.store')
  return not store.stale and store.state == 'ready' and vim.deep_equal(context, store.context)
end
local function request(method, params, callback)
  require('humanlayer.bridge').request(method, params, function(err, result)
    if err then notify('Could not prepare the task. Refresh the task list and check your host and project configuration.' .. (err.message and '\n' .. err.message or '')); return end
    callback(result)
  end)
end
local function open_created(entry, result)
  local first = not entry.opened_created
  entry.opened_created = true
  entry.state = 'created'
  require('humanlayer.views').session(result.sessionId)
  if first and entry.on_created then entry.on_created(result) end
end
function M.reconcile(entry)
  if not ready(entry.context) or not entry.prepared or entry.state == 'pending' then return end
  request('tasks.reconcile', { taskId = entry.prepared.taskId, sessionId = entry.prepared.sessionId }, function(result)
    if not ready(entry.context) then return end
    if result.outcome == 'created' then open_created(entry, result)
    else notify('Could not confirm the task was created. Keep this launch identity and check the task list; no creation was retried.') end
  end)
end
function M.send(entry)
  if entry.state ~= 'prepared' or not ready(entry.context) then return end
  entry.state = 'pending'
  require('humanlayer.bridge').request('tasks.create', { preparationId = entry.prepared.preparationId }, function(err, result)
    entry.state = not err and result.outcome or (err.code == -32000 and 'unknown' or 'rejected')
    if not ready(entry.context) then entry.state = 'unknown'; return end
    if entry.state == 'created' then open_created(entry, result)
    elseif entry.state == 'rejected' then notify('Could not create the task. Your prompt remains in the launch buffer. Check the configuration before preparing a new launch.')
    else notify('Could not confirm the task was created. Your prompt and launch IDs remain in this editor. Use :HumanLayerReconcile; creation will not be retried.') end
  end)
end
function M.prepare(entry)
  if (entry.state ~= 'editing' and entry.state ~= 'rejected') or not ready(entry.context) then return end
  local prompt = table.concat(vim.api.nvim_buf_get_lines(entry.buffer, 0, -1, false), '\n')
  if not prompt:match('%S') then notify('Enter a prompt before creating a task'); return end
  entry.state = 'preparing'
  local params = vim.tbl_extend('force', entry.input, { prompt = prompt })
  require('humanlayer.bridge').request('tasks.prepare', params, function(err, result)
    if err or not ready(entry.context) then entry.state = 'editing'; notify('Could not prepare the task. Your prompt remains in the launch buffer.' .. (err and err.message and '\n' .. err.message or '')); return end
    entry.prepared, entry.state = result, 'prepared'
    local buffer = require('humanlayer.views').buffer('humanlayer://launch-preview/' .. result.taskId)
    local permissions = { default = 'Manual', accept_edits = 'Auto-accept edits', auto = 'Automatic', bypass = 'Bypass permissions' }
    local agents = { claude = 'Claude Code', codelayer = 'Codex', fold = 'Fold' }
    local providers = { anthropic = 'Anthropic', codex = 'Codex' }
    local lines = { 'Create task?', 'Host: ' .. result.host .. ' (' .. result.hostId .. ')', 'Name: ' .. result.name, 'Workflow: ' .. result.preset,
      'Agent: ' .. (agents[result.agent] or 'Unknown'), 'Provider: ' .. (providers[result.provider] or result.provider), 'Model: ' .. result.model, 'Permissions: ' .. (permissions[result.permissionsMode] or 'Unknown'),
      'Task ID: ' .. result.taskId, 'Session ID: ' .. result.sessionId, '', 'Placement and setup:' }
    local placement = result.placement
    if placement.directory then
      table.insert(lines, 'Directory: ' .. placement.directory)
      table.insert(lines, 'Uses the existing host directory; workspace setup is deferred.')
    else
      table.insert(lines, 'Project: ' .. (placement.project or 'Unavailable'))
      table.insert(lines, 'Default repository: ' .. (placement.defaultRepository or 'Unavailable'))
      for _, repository in ipairs(placement.repositories or {}) do
        table.insert(lines, 'Repository: ' .. repository.identity)
        table.insert(lines, 'Source: ' .. (repository.source.kind == 'filesystem' and repository.source.path or 'Managed clone on this host'))
        table.insert(lines, 'Setup command: ' .. (type(repository.setupCommand) == 'string' and repository.setupCommand or 'None configured'))
      end
    end
    for _, line in ipairs({ '', 'Task prompt:', result.prompt, '', 'First session prompt:', result.firstPrompt, '', 'This preview freezes the submitted prompt. Later edits remain in the launch buffer.', 'Configured setup commands may run on the selected host.' }) do table.insert(lines, line) end
    if result.permissionsMode == 'bypass' then table.insert(lines, 'With bypass permissions, the agent can edit files, run commands, and call tools without asking.') end
    local flat = {}
    for _, line in ipairs(lines) do for _, part in ipairs(vim.split(line, '\n', { plain = true })) do table.insert(flat, part) end end
    require('humanlayer.views').write(buffer, flat)
    require('humanlayer.views').content(buffer)
    vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerReconcile', function() M.reconcile(entry) end, {})
    vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerCreate', function() M.confirm(entry) end, {})
    M.confirm(entry)
  end)
end
function M.confirm(entry)
  if entry.state ~= 'prepared' or not ready(entry.context) then return end
  vim.ui.select({ 'Cancel', 'Create task' }, { prompt = 'Create the task shown in this preview?' }, function(choice)
    if choice == 'Create task' then M.send(entry) end
    if choice ~= 'Create task' and entry.state == 'prepared' then
      entry.state, entry.prepared = 'editing', nil
      if vim.api.nvim_buf_is_valid(entry.buffer) then require('humanlayer.views').content(entry.buffer) end
    end
  end)
end
function M.disconnected()
  for _, entry in ipairs(M.launches) do
    if entry.state == 'preparing' or entry.state == 'prepared' then entry.state, entry.prepared = 'editing', nil end
  end
end
function M.edit(input, context, options)
  context = context or vim.deepcopy(require('humanlayer.store').context)
  if not ready(context) then notify('Reconnect the account that prepared this launch before creating a task'); return end
  local buffer = require('humanlayer.views').buffer('humanlayer://launch/' .. tostring(vim.uv.hrtime()))
  local entry = { buffer = buffer, input = input, context = context, state = 'editing', on_created = options and options.on_created }
  table.insert(M.launches, entry)
  vim.bo[buffer].buftype, vim.bo[buffer].filetype, vim.bo[buffer].modifiable = 'acwrite', 'markdown', true
  if options and options.prompt then vim.api.nvim_buf_set_lines(buffer, 0, -1, false, vim.split(options.prompt, '\n', { plain = true })) end
  vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerCreate', function() M.prepare(entry) end, {})
  vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerReconcile', function() M.reconcile(entry) end, {})
  vim.api.nvim_create_autocmd('BufWriteCmd', { buffer = buffer, callback = function() M.prepare(entry) end })
  require('humanlayer.subscriptions').acquire('launch:' .. buffer)
  vim.api.nvim_create_autocmd('BufWipeout', { buffer = buffer, once = true, callback = function() require('humanlayer.subscriptions').release('launch:' .. buffer) end })
  require('humanlayer.views').content(buffer)
  vim.notify('Write a multiline prompt, then :HumanLayerCreate to inspect the launch preview. Launch drafts and IDs stay in this editor only.', vim.log.levels.INFO)
  return entry
end
local function configure(input, options, context, launch)
  vim.ui.select(options.presets, { prompt = 'Choose an existing workflow', format_item = function(item) return item.label end }, function(preset)
    if not preset then return end
    input.preset = preset.id
    vim.ui.input({ prompt = 'Task name: ' }, function(name)
      if not name or not name:match('%S') then return end
      input.name = name
      vim.ui.select({ { id = 'claude', label = 'Claude Code', provider = 'anthropic', model = 'opus' }, { id = 'codelayer', label = 'Codex', provider = 'codex' }, { id = 'fold', label = 'Fold', provider = 'codex' } }, { prompt = 'Coding agent', format_item = function(item) return item.label end }, function(agent)
        if not agent then return end
        input.agent, input.provider = agent.id, agent.provider
        vim.ui.input({ prompt = 'Model supported by the selected host: ', default = agent.model or '' }, function(model)
          if not model or not model:match('%S') then return end
          input.model = model
          local modes = { { id = 'default', label = 'Manual' }, { id = 'accept_edits', label = 'Auto-accept edits' }, { id = 'bypass', label = 'Bypass permissions' } }
          if preset.id ~= 'freeform' and preset.id ~= 'small' then modes = { { id = 'bypass', label = 'Bypass permissions (required by this existing preset)' } } end
          vim.ui.select(modes, { prompt = 'Permissions - inspect the final preview before creating', format_item = function(item) return item.label end }, function(mode)
            if mode then input.permissionsMode = mode.id; M.edit(input, context, launch) end
          end)
        end)
      end)
    end)
  end)
end
function M.start(hostId, launch)
  local store = require('humanlayer.store')
  if store.stale or store.state ~= 'ready' then notify('Open the task list and connect before creating a task'); return end
  if not hostId then require('humanlayer.pickers.hosts').open(); return end
  local host = store.entities['host:' .. hostId]
  if not host or not host.online then notify('Connect this host before creating a task'); return end
  local context = vim.deepcopy(store.context)
  local projects = { { id = false, name = 'Existing directory on this host' } }
  for _, entity in pairs(store.entities) do if entity.kind == 'project' then table.insert(projects, entity) end end
  table.sort(projects, function(a, b) return a.name < b.name end)
  if launch then
    projects = vim.tbl_filter(function(project) return project.id == launch.projectId end, projects)
  end
  vim.ui.select(projects, { prompt = 'Project on ' .. host.name, format_item = function(item) return item.name end }, function(project)
    if not project or not ready(context) then return end
    local input = { hostId = hostId }
    if project.id then input.projectId = project.id end
    request('tasks.launchOptions', input, function(options)
      if not ready(context) then return end
      if launch then options.presets = vim.tbl_filter(function(preset) return preset.id == 'freeform' end, options.presets) end
      if project.id then
        vim.ui.select(options.repositories, { prompt = 'Default launch repository (all project repositories are included)', format_item = function(item) return item.identity .. (item.default and ' (project default)' or '') end }, function(repository)
          if repository then input.repositoryIdentity = repository.identity; configure(input, options, context, launch) end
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
