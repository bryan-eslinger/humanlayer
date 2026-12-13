local M = {}
local associations = require('humanlayer.associations')
local function warn(message) vim.notify(message, vim.log.levels.WARN) end
local function ready(context)
  local store = require('humanlayer.store')
  return store.state == 'ready' and not store.stale and vim.deep_equal(context, store.context)
end
local function request(context, method, input, callback)
  if not ready(context) then return end
  local child = require('humanlayer.bridge').child
  require('humanlayer.bridge').request(method, input, function(err, result)
    if not ready(context) or child ~= require('humanlayer.bridge').child then return end
    callback(err, result)
  end)
end
function M.preview(project, session, context)
  context = context or vim.deepcopy(require('humanlayer.store').context)
  request(context, 'orchestrator.instructions', { projectId = project, sessionId = session }, function(err, result)
    if err then warn('Could not prepare starter instructions. Check project membership and session access.'); return end
    require('humanlayer.composer').open(session, function(buffer)
      if not ready(context) then return end
      local composer = require('humanlayer.composer')
      local entry = composer.entries[buffer]
      local text = table.concat(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), '\n')
      if text == '' and not entry.draft.submitted and not entry.pending then
        entry.draft.orchestrator = { projectId = project, sessionId = session }
        vim.api.nvim_buf_set_lines(buffer, 0, -1, false, vim.split(result.text, '\n', { plain = true }))
      elseif not entry.draft.orchestrator or entry.draft.orchestrator.projectId ~= project then
        warn('Your existing prompt draft is unchanged. Save or send it before preparing starter instructions.'); return
      end
      if not composer.persist(buffer) then return end
      M.inspect(buffer, result)
    end)
  end)
end
function M.inspect(buffer, target)
  local composer = require('humanlayer.composer')
  local entry = composer.entries[buffer]
  if not entry or entry.pending or entry.validating then return end
  local text = table.concat(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), '\n')
  if not text:match('%S') or not composer.persist(buffer) then return end
  local tick = vim.api.nvim_buf_get_changedtick(buffer)
  local preview = require('humanlayer.views').buffer('humanlayer://orchestrator-preview/' .. require('humanlayer.state_paths').id())
  require('humanlayer.views').write(preview, vim.list_extend({ 'Initialize project orchestrator', 'Project: ' .. target.projectId, 'Session: ' .. target.sessionId, '', 'Ordinary prompt; no dependency gates or guaranteed code transfer.', 'Run :HumanLayerOrchestratorConfirm to send once, or close to cancel.', '' }, vim.split(text, '\n', { plain = true })))
  require('humanlayer.views').content(preview)
  local used = false
  local child = require('humanlayer.bridge').child
  vim.api.nvim_buf_create_user_command(preview, 'HumanLayerOrchestratorConfirm', function()
    if used then return end
    if not ready(entry.draft.context) or child ~= require('humanlayer.bridge').child or not vim.api.nvim_buf_is_valid(buffer) or tick ~= vim.api.nvim_buf_get_changedtick(buffer) then
      used = true; warn('This preview has expired. Prepare starter instructions again; your draft is unchanged.'); return
    end
    used = true
    composer.send(buffer, 'normal')
  end, {})
end
function M.associate(project, session, context, initialize)
  request(context, 'orchestrator.validate', { projectId = project, sessionId = session }, function(err)
    if err then warn('Could not associate this session. If it is still starting, wait and select the existing session again. No replacement was created; choose a session you can prompt in this project.'); return end
    if not associations.set(context, project, session) then return end
    require('humanlayer.views').session(session)
    if initialize then M.preview(project, session, context) end
  end)
end
function M.select(project, context)
  local store = require('humanlayer.store')
  local choices = {}
  for _, entity in pairs(store.entities) do
    local task = entity.kind == 'session' and store.entities['task:' .. entity.taskId]
    if task and task.projectId == project then table.insert(choices, entity) end
  end
  table.sort(choices, function(a, b) return a.id < b.id end)
  vim.ui.select(choices, { prompt = 'Associate a session without sending instructions', format_item = function(item) return item.name .. ' (' .. item.id .. ')' end }, function(session)
    if session and ready(context) then M.associate(project, session.id, context) end
  end)
end
function M.create(project, context)
  local hosts = {}
  for _, entity in pairs(require('humanlayer.store').entities) do if entity.kind == 'host' and entity.online then table.insert(hosts, entity) end end
  table.sort(hosts, function(a, b) return a.id < b.id end)
  vim.ui.select(hosts, { prompt = 'Host for an ordinary freeform session', format_item = function(item) return item.name end }, function(host)
    if not host or not ready(context) then return end
    require('humanlayer.launcher').start(host.id, { projectId = project,
      prompt = 'Wait for the user to explicitly initialize project orchestration. Do not run tools, create workers, or change files.',
      on_created = function(result) if ready(context) then M.associate(project, result.sessionId, context, true) end end })
  end)
end
function M.manage(project, context, session, stale)
  local choices = { 'Cancel', 'Select or replace session', 'Create freeform session', 'Clear local association' }
  if session and not stale then table.insert(choices, 2, 'Preview starter instructions') end
  vim.ui.select(choices, { prompt = stale and 'Association unavailable or conflicting. Nothing was sent; replace or clear it.' or 'Project orchestrator actions' }, function(choice)
    if not ready(context) then return end
    if choice == 'Select or replace session' then M.select(project, context)
    elseif choice == 'Create freeform session' then M.create(project, context)
    elseif choice == 'Clear local association' then associations.set(context, project, nil)
    elseif choice == 'Preview starter instructions' then M.preview(project, session, context) end
  end)
end
function M.open(project)
  local context = vim.deepcopy(require('humanlayer.store').context)
  if not ready(context) then warn('Open the task list and reconnect before choosing an orchestrator.'); return end
  local session, conflict = associations.read(context, project)
  if not session then M.manage(project, context, nil, conflict); return end
  request(context, 'orchestrator.validate', { projectId = project, sessionId = session }, function(err)
    if not err then require('humanlayer.views').session(session) end
    M.manage(project, context, session, err ~= nil)
  end)
end
function M.choose()
  local context = vim.deepcopy(require('humanlayer.store').context)
  if not ready(context) then warn('Open the task list and reconnect before choosing an orchestrator.'); return end
  local projects = {}
  for _, entity in pairs(require('humanlayer.store').entities) do if entity.kind == 'project' then table.insert(projects, entity) end end
  table.sort(projects, function(a, b) return a.id < b.id end)
  vim.ui.select(projects, { prompt = 'Project orchestrator', format_item = function(item) return item.name end }, function(project)
    if project and ready(context) then M.open(project.id) end
  end)
end
return M
