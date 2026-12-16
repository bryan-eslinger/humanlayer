local M = { pending = {}, uncertain = {} }
local function notify(message) vim.notify(message, vim.log.levels.WARN) end
function M.invalidate(taskId)
  local store = require('humanlayer.store')
  store.diff_unavailable = store.diff_unavailable or {}
  store.diff_unavailable[taskId] = 'Archived or archive outcome unconfirmed - backend diff streams may have been deleted. Any retained snapshot is historical, not a current remote diff.'
  local diff = package.loaded['humanlayer.diff']
  if diff then diff.invalidate(taskId) end
  local subscriptions = require('humanlayer.subscriptions')
  if subscriptions.diffs[taskId] then
    if subscriptions.ready then require('humanlayer.bridge').request('diff.close', { taskId = taskId }, function() end) end
    subscriptions.diffs[taskId] = nil
    subscriptions.release('diff:' .. taskId)
  end
  store.diffs[taskId] = nil
  store.changed()
end
function M.run(method, params)
  local store = require('humanlayer.store')
  if store.stale or store.state ~= 'ready' then notify('Connect and refresh the task list before managing tasks'); return end
  local key = method .. ':' .. (params.taskId or params.sessionId)
  if M.pending[key] or M.uncertain[key] then notify('Check this action in HumanLayer before taking further action. It will not be sent again in this editor.'); return end
  local context = vim.deepcopy(store.context)
  M.pending[key] = true
  require('humanlayer.bridge').request(method, params, function(err, result)
    M.pending[key] = nil
    if not vim.deep_equal(context, store.context) then return end
    local outcome = not err and result.outcome or (err.code == -32000 and 'unknown' or 'rejected')
    if outcome == 'unknown' then M.uncertain[key] = true end
    if method == 'tasks.archive' and params.archived and outcome ~= 'rejected' then M.invalidate(params.taskId) end
    if outcome == 'applied' then vim.notify('Action applied. The task list will reflect the next update.', vim.log.levels.INFO)
    elseif outcome == 'rejected' or (err and err.code ~= -32000) then notify('Could not apply the action. Refresh the task list and check eligibility.' .. (err and err.message and '\n' .. err.message or ''))
    else notify('Could not confirm the action. Check the task or session in HumanLayer; no action was retried.') end
  end)
end
function M.archive(taskId, archived)
  local context = vim.deepcopy(require('humanlayer.store').context)
  local verb = archived and 'Archive' or 'Unarchive'
  local choices = { 'Cancel', verb .. ' task only', verb .. ' task and all sessions' }
  local prompt = archived and 'Archive task? Backend diff streams are deleted either way. Including sessions interrupts active sessions and archives every session. Retained snapshots are historical.' or 'Unarchive task? Choose whether to unarchive every session too. Deleted diff streams are not restored by this action.'
  vim.ui.select(choices, { prompt = prompt }, function(choice)
    if not vim.deep_equal(context, require('humanlayer.store').context) then return end
    if choice == choices[2] or choice == choices[3] then M.run('tasks.archive', { taskId = taskId, archived = archived, cascadeToSessions = choice == choices[3], confirmed = true }) end
  end)
end
function M.choose(taskId, sessionId, telescope)
  local store = require('humanlayer.store')
  if store.stale then notify('Connect and refresh the task list before managing tasks'); return end
  local context = vim.deepcopy(store.context)
  local options = {}
  if taskId then options = { 'Rename task', 'Archive task' } end
  if sessionId then table.insert(options, 'Interrupt session') end
  local function selected(choice)
    if not vim.deep_equal(context, store.context) then return end
    if choice == 'Rename task' then
      vim.ui.input({ prompt = 'Task name: ', default = (store.entities['task:' .. taskId] or {}).name }, function(name)
        if name and name:match('%S') and vim.deep_equal(context, store.context) then M.run('tasks.rename', { taskId = taskId, name = name }) end
      end)
    elseif choice == 'Archive task' then M.archive(taskId, true)
    elseif choice == 'Interrupt session' then
      vim.ui.select({ 'Cancel', 'Interrupt session' }, { prompt = 'Interrupt this session without sending a prompt?' }, function(answer)
        if answer == 'Interrupt session' and vim.deep_equal(context, store.context) then M.run('session.interrupt', { sessionId = sessionId, confirmed = true }) end
      end)
    end
  end
  if telescope then
    local common = require('humanlayer.pickers.common')
    common.open({ title = 'Manage selected task or session', entries = function()
      local rows = {}
      if taskId and not store.entities['task:' .. taskId] then return rows end
      if sessionId and not store.entities['session:' .. sessionId] then return rows end
      for _, option in ipairs(options) do rows[#rows + 1] = common.entry(option, option) end
      return rows
    end, select = function(row) selected(row.value) end })
  else vim.ui.select(options, { prompt = 'Manage selected task or session' }, selected) end
end
function M.archived()
  local store = require('humanlayer.store')
  if store.stale then notify('Open the task list and connect before restoring tasks'); return end
  local context = vim.deepcopy(store.context)
  require('humanlayer.bridge').request('tasks.archived', {}, function(err, tasks)
    if err then notify('Could not load archived tasks. Refresh and retry.'); return end
    if not vim.deep_equal(context, store.context) then return end
    vim.ui.select(tasks, { prompt = 'Choose an archived task you own', format_item = function(task) return task.name end }, function(task)
      if task and vim.deep_equal(context, store.context) then M.archive(task.id, false) end
    end)
  end)
end
function M.bind(buffer, resolve)
  local choose = function() local taskId, sessionId = resolve(); if taskId or sessionId then M.choose(taskId, sessionId) end end
  vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerTaskActions', choose, {})
  vim.keymap.set('n', 'm', choose, { buffer = buffer, desc = 'Manage selected task or session' })
end
return M
