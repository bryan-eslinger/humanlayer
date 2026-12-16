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
store.identity({ accountId = 'attention-user', organizationId = 'test-org', environment = 'local', apiOrigin = 'http://localhost:8700', syncOrigin = 'http://localhost:8888' })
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
assert(needs.count() == 3 and needs.status() == 'Needs you: 3', 'Count unread, requests, and failure separately')
local helper = dofile(vim.env.HUMANLAYER_TEST_SPEC .. '/picker_helpers.lua')
local picker = needs.open()
helper.choose(picker, 'unread:s2')
assert(vim.api.nvim_get_current_buf() == conversation.buffers.s2, 'Needs you opens the actual source session')
assert(not unread.sessions.s2)
update('s2', 'Running'); update('s2', 'Idle')
assert(not unread.sessions.s2, 'Visible conversations do not become unread')
conversation.open('s1')
assert(#store.attention('s1') == 1, 'Viewing a conversation never dismisses approval')
picker = needs.open()
helper.choose(picker, summary.id)
assert(vim.api.nvim_buf_get_name(0):find('humanlayer://request/'), 'Attention opens the inspected request, not a replacement session')
assert(#store.attention('s1') == 1, 'Opening a request never answers it')
conversation.open('s1')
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
store.identity({ accountId = 'different-user' })
snapshot('different-user')
unread.sessions.s2 = true
package.loaded['humanlayer.unread'] = nil
assert(not next(require('humanlayer.unread').sessions), 'Unread has no persistent state to restore in a fresh runtime')
