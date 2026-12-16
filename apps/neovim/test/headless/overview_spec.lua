local fixture = vim.json.decode(table.concat(vim.fn.readfile(vim.env.HUMANLAYER_TEST_FIXTURE), '\n'))
local store = require('humanlayer.store')
local starts, requests = 0, {}
package.loaded['humanlayer.bridge'] = {
  ensure = function() starts = starts + 1 end,
  request = function(method, _, callback)
    table.insert(requests, method)
    if method == 'overview.subscribe' then
      callback(nil, { subscriptionId = fixture.subscriptionId, generation = fixture.generation })
    else callback(nil, {}) end
  end,
  failed = function() error('Unexpected bridge failure') end,
}
local subscriptions = require('humanlayer.subscriptions')
subscriptions.acquire('test')
subscriptions.connected()
assert(store.apply(fixture) == 'applied')
assert(#store.tasks() == 8, 'Do not truncate at five tasks')
local tree = require('humanlayer.tree')
tree.select_task('t1')
local window, buffer = tree.window, tree.buffer
assert(vim.bo[buffer].modifiable == false)
assert(#require('humanlayer.pickers.tasks').entries() == 8)
local task_ids = {}
for _, row in ipairs(tree.project()) do if row.kind == 'task' then task_ids[row.id] = true end end
for _, entry in ipairs(require('humanlayer.pickers.tasks').entries()) do
  tree.select_task(entry.value)
end
task_ids = {}
for _, row in ipairs(tree.project()) do if row.kind == 'task' then task_ids[row.id] = true end end
for _, entry in ipairs(require('humanlayer.pickers.tasks').entries()) do assert(task_ids[entry.value]) end
tree.select_task('t1')
for index, row in ipairs(tree.rows) do
  if row.key == 'task:t1' then vim.api.nvim_win_set_cursor(window, { index + 2, 0 }) end
end
store.apply({ subscriptionId = fixture.subscriptionId, generation = fixture.generation, seq = 2,
  kind = 'upsert', entity = { kind = 'task', id = 't1', name = 'Renamed', projectId = 'p1' } })
assert(tree.window == window and tree.buffer == buffer)
assert(tree.rows[vim.api.nvim_win_get_cursor(window)[1] - 2].key == 'task:t1')
assert(tree.expanded['task:t1'])
store.apply({ subscriptionId = fixture.subscriptionId, generation = fixture.generation, seq = 3,
  kind = 'remove', entityId = 'task:t2' })
assert(#store.tasks() == 7)
assert(#require('humanlayer.pickers.tasks').entries() == 7)
assert(store.apply({ subscriptionId = 'old', generation = 'old', seq = 4 }) == 'ignored')
subscriptions.event({ subscriptionId = fixture.subscriptionId, generation = fixture.generation, seq = 5, kind = 'remove', entityId = 'task:t1' })
assert(store.stale and requests[#requests] == 'overview.subscribe', 'Gaps resubscribe and mark retained state stale')
assert(store.entities['task:t1'], 'Keep offline data until fresh snapshot')
store.apply(fixture)
assert(#store.tasks() == 8)
require('humanlayer.views').session('s1')
assert(vim.api.nvim_win_is_valid(window), 'Session view must not replace the side tree')
assert(#vim.api.nvim_list_wins() >= 2)
require('humanlayer.pickers.tasks').open()
local picker = require('telescope.actions.state').get_current_picker(vim.api.nvim_get_current_buf())
assert(picker, 'Open the real Telescope picker')
require('telescope.actions').close(picker.prompt_bufnr)
require('humanlayer.commands').run('open')
picker = require('telescope.actions.state').get_current_picker(vim.api.nvim_get_current_buf())
assert(picker, 'Default workspace entry is picker-first; the tree remains explicit')
require('telescope.actions').close(picker.prompt_bufnr)
vim.cmd('colorscheme default')
assert(vim.api.nvim_get_hl(0, { name = 'HumanLayerProject' }).link == 'Directory')
assert(starts > 0)
