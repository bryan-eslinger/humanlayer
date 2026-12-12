local store = require('humanlayer.store')
local unread = require('humanlayer.unread')
local requests = require('humanlayer.requests')
local conversation = require('humanlayer.conversation')
local needs = require('humanlayer.needs_you')
local fixture = vim.json.decode(table.concat(vim.fn.readfile(vim.env.HUMANLAYER_TEST_REQUEST), '\n'))
local summary = vim.deepcopy(fixture)
summary.kind, summary.questions, summary.details = 'request', nil, nil
local calls, pending = {}, nil
package.loaded['humanlayer.bridge'] = {
  ensure = function() end,
  request = function(method, params, callback)
    table.insert(calls, { method = method, params = params })
    if method == 'request.inspect' then callback(nil, vim.deepcopy(fixture))
    elseif method == 'request.respond' then pending = callback
    else callback(nil, { subscriptionId = method, generation = method }) end
  end,
  failed = function() error('Unexpected failure') end,
}
store.identity({ accountId = 'attention-user' })
unread.reset()
local entities = {
  { kind = 'project', id = 'p1', name = 'First project' }, { kind = 'project', id = 'p2', name = 'Second project' },
  { kind = 'task', id = 't1', name = 'First task', projectId = 'p1' }, { kind = 'task', id = 't2', name = 'Second task', projectId = 'p2' },
  { kind = 'session', id = 's1', taskId = 't1', name = 'Question', status = 'Idle' },
  { kind = 'session', id = 's2', taskId = 't1', name = 'Worker', status = 'Running' },
  { kind = 'session', id = 's3', taskId = 't2', name = 'Failed worker', status = 'Failed' },
  summary,
}
local function snapshot(generation)
  store.begin({ subscriptionId = 'attention', generation = generation })
  store.apply({ subscriptionId = 'attention', generation = generation, seq = 1, kind = 'snapshot', entities = entities })
end
local function update(id, status)
  local entity = vim.deepcopy(store.entities['session:' .. id])
  entity.status = status
  store.apply({ subscriptionId = store.subscription.subscriptionId, generation = store.subscription.generation, seq = store.seq + 1, kind = 'upsert', entity = entity })
end
snapshot('first')
assert(not next(unread.sessions), 'A fresh editor snapshot creates no historical unread')
assert(#needs.entries() == 2, 'Only structured requests and failures need attention')
update('s2', 'Idle')
assert(unread.sessions.s2)
local task = store.tasks()[1]
assert(task.unread and task.attention == 1, 'Aggregate multiple sessions even while collapsed')
local tree = require('humanlayer.tree')
tree.expanded['project:p1'], tree.expanded['task:t1'] = true, nil
local label
for _, row in ipairs(tree.project()) do if row.key == 'task:t1' then label = row.label end end
assert(label:find('Unread') and label:find('Needs you: 1'))
assert(require('humanlayer.pickers.tasks').entries()[1].display:find('Unread'))
require('humanlayer.views').content(require('humanlayer.views').buffer('humanlayer://artifact-test'))
require('humanlayer.views').content(require('humanlayer.views').buffer('humanlayer://diff-test'))
assert(unread.sessions.s2, 'Artifact/diff navigation does not mark conversations read')
store.status('offline')
snapshot('reconnect')
assert(unread.sessions.s2, 'Bridge recovery retains unread')
assert(not unread.sessions.s1, 'Reconnect snapshots do not invent unread')
needs.open()
local target
for index, row in ipairs(needs.rows) do if row.sessionId == 's2' then target = index end end
vim.api.nvim_win_set_cursor(0, { target + 3, 0 })
needs.activate()
assert(vim.api.nvim_get_current_buf() == conversation.buffers.s2, 'Needs you opens the actual source session')
assert(not unread.sessions.s2)
update('s2', 'Running'); update('s2', 'Idle')
assert(not unread.sessions.s2, 'Visible conversations do not become unread')
conversation.open('s1')
assert(#store.attention('s1') == 1, 'Viewing a conversation never dismisses approval')
local previous_select = vim.ui.select
local chosen_request
vim.ui.select = function(items, _, callback)
  assert(#items == 1 and items[1].id == summary.id, 'The transcript command selects requests for its actual session')
  chosen_request = items[1]
  callback(nil)
end
vim.cmd('HumanLayerRequests')
assert(chosen_request and chosen_request.sessionId == 's1')
vim.ui.select = previous_select
requests.inspect(summary)
assert(not vim.bo[vim.api.nvim_get_current_buf()].modifiable)
local select, input = vim.ui.select, vim.ui.input
local selections = { 'Unit', 'Integration', 'Write your own answer', 'Send response' }
vim.ui.select = function(items, _, callback)
  local wanted = table.remove(selections, 1)
  for _, item in ipairs(items) do
    if item == wanted or (type(item) == 'table' and (item.value == wanted or item.label == wanted)) then callback(item); return end
  end
  error('Missing selection: ' .. tostring(wanted))
end
vim.ui.input = function(_, callback) callback('Also lint') end
requests.answer(fixture)
assert(calls[#calls].method == 'request.respond')
assert(vim.deep_equal(calls[#calls].params.answers, { { selections = { 'Unit', 'Integration' }, text = 'Also lint' } }))
local count = #calls
requests.send(fixture, { action = 'answer', feedback = 'duplicate' })
assert(#calls == count)
pending({ code = -32000 })
assert(requests.outcomes[fixture.id .. ':' .. fixture.revision] == 'unknown')
assert(vim.api.nvim_buf_get_lines(requests.previews[fixture.id .. ':' .. fixture.revision].buffer, 0, -1, false)[6] == 'Also lint', 'Unknown question responses retain the exact preview in memory')
snapshot('after-unknown')
requests.send(fixture, { action = 'answer', feedback = 'no replay' })
assert(#calls == count, 'Bridge recovery cannot replay uncertain responses')
requests.outcomes = {}
requests.edit(fixture, 'answer')
local feedback = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_lines(feedback, 0, -1, false, { 'Exact answer', '', '  keep indentation' })
selections = { 'Send response' }
vim.cmd('HumanLayerRespond')
pending(nil, { outcome = 'rejected' })
assert(vim.api.nvim_buf_get_lines(feedback, 0, -1, false)[3] == '  keep indentation')
assert(not requests.outcomes[fixture.id .. ':' .. fixture.revision])
store.stale = true
count = #calls
requests.send(fixture, { action = 'answer', feedback = 'offline' })
assert(#calls == count)
store.stale = false
local scoped = vim.tbl_extend('force', fixture, { context = vim.deepcopy(store.context) })
store.identity({ accountId = 'different-user' })
snapshot('different-user')
requests.send(scoped, { action = 'answer', feedback = 'wrong account' })
assert(#calls == count, 'Old request buffers cannot respond as another account')
unread.sessions.s2 = true
package.loaded['humanlayer.unread'] = nil
assert(not next(require('humanlayer.unread').sessions), 'Unread has no persistent state to restore in a fresh runtime')
vim.ui.select, vim.ui.input = select, input
