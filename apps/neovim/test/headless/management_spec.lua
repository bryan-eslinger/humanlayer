local store = require('humanlayer.store')
local hosts, launcher, actions = require('humanlayer.hosts'), require('humanlayer.launcher'), require('humanlayer.task_actions')
store.identity({ accountId = 'management-user', organizationId = 'management-org', environment = 'local', apiOrigin = 'http://localhost:8700', syncOrigin = 'http://localhost:8888' })
store.state, store.stale = 'ready', false
store.entities = {
  ['project:p1'] = { kind = 'project', id = 'p1', name = 'First project' },
  ['task:t1'] = { kind = 'task', id = 't1', name = 'First task', projectId = 'p1' },
  ['session:s1'] = { kind = 'session', id = 's1', taskId = 't1', name = 'Worker', status = 'Running' },
}
local host = vim.json.decode(table.concat(vim.fn.readfile(vim.env.HUMANLAYER_TEST_HOST), '\n'))
host.capturedAt = os.time() * 1000 - 59000
store.entities['host:chosen'] = host
store.entities['session:s1'].hostId = 'chosen'
store.entities['session:s1'].activity = 'Inspecting tests'
local now = host.capturedAt
assert(hosts.freshness(host, now + 59999) == 'Fresh sample')
assert(hosts.freshness(host, now + 60000) == 'Stale sample')
local missing = vim.deepcopy(host); missing.capturedAt, missing.cpuPct = vim.NIL, vim.NIL
assert(hosts.freshness(missing) == 'Telemetry unavailable')
missing.online = false
assert(hosts.freshness(missing):find('Offline'))
local lines = table.concat(hosts.lines(host), '\n')
assert(lines:find('Disk free: Unavailable') and lines:find('partial list') and lines:find('Inspecting tests'))
assert(lines:find('CPU: 0.0%%') and lines:find('Session details unavailable'))
local tree = require('humanlayer.tree')
local tree_window = tree.window
local calls, create_callback = {}, nil
package.loaded['humanlayer.bridge'] = {
  ensure = function() end, failed = function() error('Unexpected bridge failure') end,
  request = function(method, params, callback)
    table.insert(calls, { method = method, params = params })
    if method == 'tasks.launchOptions' then callback(nil, { models = { { provider = 'anthropic', value = 'opus', label = 'Opus', effortLevels = { 'high' }, supportsAutoMode = true } }, presets = { { id = 'freeform', label = 'Freeform' } }, repositories = { { identity = 'github.com/example/repo', default = true } } })
    elseif method == 'tasks.prepare' then callback(nil, { preparationId = 'prepared', taskId = params.prompt == 'Cancelled prompt' and 'cancelled-task' or 'new-task', sessionId = 'new-session', name = params.name,
      hostId = params.hostId, host = 'Chosen host', preset = 'Freeform', agent = params.agent, provider = params.provider, model = params.model, permissionsMode = params.permissionsMode,
      prompt = params.prompt, firstPrompt = params.prompt, placement = { repository = params.repositoryIdentity } })
    elseif method == 'tasks.create' then create_callback = callback
    elseif method == 'tasks.reconcile' then callback(nil, { outcome = 'created', taskId = 'new-task', sessionId = 'new-session' })
    elseif method == 'tasks.archiveImpact' then callback(nil, { sessions = { { id = 's1', name = 'Worker', status = 'running' } } })
    elseif method == 'tasks.archive' or method == 'tasks.rename' or method == 'session.interrupt' then callback(nil, { outcome = 'applied' })
    elseif method == 'tasks.archived' then callback(nil, { { id = 'archived', name = 'Archived task' } })
    else callback(nil, { subscriptionId = method, generation = method }) end
  end,
}
local host_buffer = hosts.open('chosen')
assert(tree.window == tree_window and vim.api.nvim_win_is_valid(tree_window), 'Host summary preserves global project tree')
vim.api.nvim_win_set_cursor(0, { 10, 0 })
assert(vim.wait(2500, function() return table.concat(vim.api.nvim_buf_get_lines(host_buffer, 0, -1, false), '\n'):find('Stale sample') end), 'Capture must age on a timer without a backend update')
assert(vim.api.nvim_win_get_cursor(0)[1] == 10, 'Telemetry timers must not move the reader')
require('humanlayer.commands').run('hosts')
local picker = require('telescope.actions.state').get_current_picker(vim.api.nvim_get_current_buf())
assert(picker and #require('humanlayer.pickers.hosts').entries() == 1)
require('telescope.actions').close(picker.prompt_bufnr)
assert(not require('humanlayer.subscriptions').interests['host-picker'])
vim.wait(20, function() return false end)
for key in pairs(require('humanlayer.subscriptions').interests) do assert(not key:match('^picker:'), 'Closed host picker releases its metadata interest') end
local old_select, old_input = vim.ui.select, vim.ui.input
local selections = { 'First project', 'github.com/example/repo', 'Freeform', 'Claude Code', 'Manual' }
vim.ui.select = function(items, _, callback)
  local wanted = table.remove(selections, 1)
  for _, item in ipairs(items) do
    if item == wanted or type(item) == 'table' and (item.name == wanted or item.label == wanted or item.identity == wanted) then callback(item); return end
  end
  error('Missing selection: ' .. tostring(wanted))
end
local inputs = { 'Task name', 'opus' }
vim.ui.input = function(_, callback) callback(table.remove(inputs, 1)) end
vim.api.nvim_set_current_buf(host_buffer)
vim.cmd('HumanLayerCreate')
local function pick(value)
  local current = require('telescope.actions.state').get_current_picker(vim.api.nvim_get_current_buf())
  dofile(vim.env.HUMANLAYER_TEST_SPEC .. '/picker_helpers.lua').choose(current, value)
end
pick('2') -- Existing directory sorts before First project.
pick('1'); pick('1'); pick('1'); pick('1'); pick('2'); pick('1')
local entry = launcher.launches[#launcher.launches]
assert(entry.input.hostId == 'chosen' and entry.input.projectId == 'p1' and entry.input.repositoryIdentity == 'github.com/example/repo')
assert(entry.input.effort == 'high', 'Real Telescope settings propagate effort')
vim.api.nvim_buf_set_lines(entry.buffer, 0, -1, false, { 'Exact launch prompt', '', '  indentation' })
selections = { 'Create task' }
vim.cmd('write')
assert(entry.state == 'pending' and calls[#calls].method == 'tasks.create')
assert(vim.bo[vim.api.nvim_get_current_buf()].modifiable, 'Write launches directly without replacing the editable prompt')
assert(entry.prepared.prompt == 'Exact launch prompt\n\n  indentation')
local count = #calls
launcher.send(entry)
assert(#calls == count)
vim.api.nvim_buf_set_lines(entry.buffer, 0, -1, false, { 'Newer draft' })
create_callback({ code = -32000 })
assert(entry.state == 'unknown')
launcher.send(entry)
assert(#calls == count, 'Unknown create must not replay')
launcher.reconcile(entry)
assert(entry.state == 'created' and calls[count + 1].method == 'tasks.reconcile')
assert(vim.api.nvim_buf_get_name(0) == 'humanlayer://session/new-session')
assert(vim.api.nvim_buf_get_lines(entry.buffer, 0, -1, false)[1] == 'Newer draft')
selections = { 'Archive task only' }
actions.archive('t1', true)
pick('Archive task only')
assert(calls[#calls].params.cascadeToSessions == false and calls[#calls].params.confirmed)
assert(store.diff_unavailable.t1:find('historical'))
actions.archive('t1', true)
pick('Stop and archive task and all sessions')
assert(calls[#calls].method == 'tasks.archive' and calls[#calls].params.cascadeToSessions == true and calls[#calls].params.archived == true)
selections = { 'Unarchive task and all sessions' }
actions.archive('t1', false)
pick('Unarchive task')
assert(calls[#calls].params.cascadeToSessions == false and calls[#calls].params.archived == false)
assert(store.diff_unavailable.t1, 'Unarchive cannot restore deleted streams or revalidate old caches')
tree.expanded['project:p1'], tree.expanded['task:t1'], tree.expanded['task:t1:Changes'] = true, true, true
local historical = false
for _, row in ipairs(tree.project()) do if row.label:find('historical') then historical = true end end
assert(historical, 'Retained change data must not be presented as a current remote diff')
selections = { 'Rename task' }; inputs = { 'Renamed from buffer' }
require('humanlayer.conversation').open('s1')
vim.cmd('HumanLayerTaskActions')
local namebuf = vim.api.nvim_get_current_buf()
assert(vim.api.nvim_buf_get_name(namebuf):find('humanlayer://task%-name/'))
vim.api.nvim_buf_set_lines(namebuf, 0, -1, false, { 'Renamed from buffer' })
vim.cmd('write')
assert(calls[#calls].method == 'tasks.rename' and calls[#calls].params.name == 'Renamed from buffer')
selections = { 'Interrupt session', 'Interrupt session' }
actions.choose('t1', 's1')
assert(calls[#calls].method == 'session.interrupt' and calls[#calls].params.sessionId == 's1')
assert(calls[#calls].params.text == nil, 'Interruption does not send a prompt')
selections = { 'Cancel' }; count = #calls
actions.archive('t1', true)
pick('Cancel')
assert(#calls == count + 1, 'Cancellation only inspects affected sessions')
local cancelled = launcher.edit(entry.input)
vim.api.nvim_buf_set_lines(cancelled.buffer, 0, -1, false, { 'Cancelled prompt' })
count = #calls
vim.cmd('hide')
assert(cancelled.state == 'editing' and cancelled.prepared == nil and #calls == count, 'Closing a prompt preserves it without launching')
local records = require('humanlayer.drafts').list(cancelled.context, 'launches')
assert(vim.tbl_contains(vim.tbl_map(function(record) return record.text end, records), 'Cancelled prompt'))
local drafts = require('humanlayer.drafts')
local base
for _, record in ipairs(records) do if record.text == 'Cancelled prompt' then base = record end end
local branches = {}
for index = 1, 2 do
  local draft = drafts.new(cancelled.context, 'launches', base)
  draft.text = 'Concurrent launch branch ' .. index
  assert(drafts.save(draft))
end
for _, record in ipairs(drafts.list(cancelled.context, 'launches')) do
  if record.text:find('Concurrent launch branch', 1, true) then branches[#branches + 1] = launcher.restore(record) end
end
assert(#branches == 2 and branches[1].buffer ~= branches[2].buffer, 'Concurrent launch heads restore independently without overwriting each other')
assert(#calls == count, 'Restoring concurrent launch revisions never dispatches')
local save = drafts.save
drafts.save = function() return nil end
launcher.prepare(branches[1])
assert(branches[1].state == 'editing' and #calls == count, 'Failed private save blocks launch preparation')
drafts.save = save
require('humanlayer.views').content(branches[1].buffer)
local destination = vim.fn.tempname()
assert(not pcall(vim.cmd, 'write ' .. vim.fn.fnameescape(destination)))
assert(vim.fn.filereadable(destination) == 0 and #calls == count, 'Alternate writes neither export sensitive launch drafts nor start them')
assert(not vim.bo[branches[1].buffer].modeline and not vim.bo[branches[1].buffer].swapfile and not vim.bo[branches[1].buffer].undofile)
local original_request = package.loaded['humanlayer.bridge'].request
package.loaded['humanlayer.bridge'].request = function(method, params, callback)
  table.insert(calls, { method = method, params = params })
  callback({ code = -32000 })
end
actions.run('tasks.archive', { taskId = 'unknown-archive', archived = true, cascadeToSessions = true, confirmed = true })
assert(actions.uncertain[require('humanlayer.state_paths').scope(store.context) .. ':tasks.archive:unknown-archive'] and store.diff_unavailable['unknown-archive'])
count = #calls
actions.run('tasks.archive', { taskId = 'unknown-archive', archived = true, cascadeToSessions = true, confirmed = true })
assert(#calls == count, 'Unknown management mutations do not replay')
package.loaded['humanlayer.bridge'].request = original_request
store.stale = true
actions.run('tasks.rename', { taskId = 't1', name = 'Stale' })
assert(#calls == count)
store.stale = false
store.identity({ accountId = 'another-user' })
launcher.reconcile(entry)
assert(#calls == count, 'Old launch buffers cannot reconcile as a new identity')
vim.ui.select, vim.ui.input = old_select, old_input
vim.api.nvim_buf_delete(host_buffer, { force = true })
assert(not require('humanlayer.subscriptions').interests['host:' .. host_buffer])
