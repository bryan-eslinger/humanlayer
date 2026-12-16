local store, drafts = require('humanlayer.store'), require('humanlayer.drafts')
local feedback, names, links = require('humanlayer.feedback'), require('humanlayer.task_name'), require('humanlayer.links')
local bridge = package.loaded['humanlayer.bridge']
store.context = { accountId = 'phase10', organizationId = 'phase10', environment = 'test', apiOrigin = 'http://localhost:1', syncOrigin = 'http://localhost:2' }
store.state, store.stale = 'ready', false
store.entities = { ['task:review-task'] = { kind = 'task', id = 'review-task', name = 'Original name', slug = 'review-slug' } }
local calls, callback = {}, nil
package.loaded['humanlayer.bridge'] = { ensure = function() end, request = function(method, input, done)
  calls[#calls + 1] = { method = method, input = vim.deepcopy(input) }
  if method == 'review.sendFeedback' then callback = done
  elseif method == 'tasks.rename' then done(nil, { outcome = 'applied' })
  elseif method == 'artifact.resolve' then done(nil, { taskId = input.taskId, artifactId = 'artifact-link' })
  else done(nil, {}) end
end }
local buf = feedback.open('review-task', { text = 'Exact feedback', feedback = { taskId = 'review-task', sessionId = 'recipient', name = 'Recipient', threadIds = { 'thread' } } })
assert(not vim.bo[buf].swapfile and not vim.bo[buf].undofile and not vim.bo[buf].modeline)
local save = drafts.save
drafts.save = function() return nil end
local count = #calls
vim.cmd('write')
assert(#calls == count and feedback.entries[buf].draft.submitted == nil, 'Local preservation is required before feedback dispatch')
drafts.save = save
local path = vim.fn.tempname()
assert(not pcall(vim.cmd, 'write ' .. vim.fn.fnameescape(path)))
assert(vim.fn.filereadable(path) == 0)
vim.cmd('write!')
assert(calls[#calls].input.mode == 'interrupt')
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'Same feedback after newer edits' })
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'Exact feedback' })
callback(nil, { outcome = 'queued' })
assert(feedback.entries[buf].draft.text == 'Exact feedback', 'An accepted earlier changedtick cannot erase newer identical text')
local current = feedback.entries[buf].draft
local before = current.parent
vim.cmd('hide enew')
assert(feedback.entries[buf].draft.text == 'Exact feedback')
local record = drafts.list(store.context, 'feedback:review-task')[1]
assert(record.id == before)
local branches = {}
for i = 1, 2 do
  local draft = drafts.new(store.context, 'feedback:review-task', record)
  draft.text = 'Concurrent feedback ' .. i
  assert(drafts.save(draft))
end
count = #calls
for _, head in ipairs(drafts.list(store.context, 'feedback:review-task')) do branches[#branches + 1] = feedback.open('review-task', head) end
assert(#branches == 2 and branches[1] ~= branches[2] and #calls == count, 'Concurrent feedback restores independently without touching another draft or sending')
store.context.accountId = 'different'
feedback.send(branches[1], 'normal')
assert(#calls == count)
store.context.accountId = 'phase10'
local wiped = feedback.open('review-task', { text = 'Accepted after wipe', feedback = current.feedback })
vim.cmd('write')
local wiped_entry = feedback.entries[wiped]
vim.api.nvim_buf_delete(wiped, { force = true })
callback(nil, { outcome = 'queued' })
assert(wiped_entry.draft.text == '' and not wiped_entry.draft.submitted, 'Acceptance after wipe retires only the unchanged submitted revision')
local function keys(value)
  vim.v.errmsg = ''
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(value, true, false, true), 'xt', false)
  assert(vim.v.errmsg == '', vim.v.errmsg)
end
local namebuf = names.open('review-task')
keys('<Esc>')
count = #calls
keys('iDiscarded name<Esc>')
assert(vim.api.nvim_buf_get_lines(namebuf, 0, -1, false)[1] == 'Original name')
assert(#calls == count, 'Esc cancels task-name editing without any rename')
keys('0RReplacement<C-O>:write<CR>')
keys('<C-\\><C-N>')
assert(calls[#calls].method == 'tasks.rename' and calls[#calls].input.name == 'Replacementme', vim.inspect(calls[#calls]))
assert(names.entries[namebuf].original == 'Replacementme' and not vim.bo[namebuf].modified)
local root, unrelated = vim.fn.tempname(), vim.fn.tempname()
vim.fn.mkdir(root, 'p'); vim.fn.mkdir(unrelated, 'p')
vim.fn.writefile({ 'task workspace file' }, root .. '/same.txt')
vim.fn.writefile({ 'unrelated cwd file' }, unrelated .. '/same.txt')
local cwd, config = vim.fn.getcwd(), require('humanlayer.config').values
vim.cmd('lcd ' .. vim.fn.fnameescape(unrelated))
local original_open, opened = require('humanlayer.artifacts').open, nil
require('humanlayer.artifacts').open = function(task, artifact) opened = { task, artifact } end
links.file('review-task', '.humanlayer/tasks/review-slug/plan.md')
assert(vim.deep_equal(opened, { 'review-task', 'artifact-link' }))
count = #calls; opened = nil
links.file('review-task', '.humanlayer/tasks/some-other-task/plan.md')
assert(#calls == count and not opened, 'Explicit other-task paths never redirect to this task')
local previous = vim.api.nvim_get_current_buf()
links.file('review-task', 'same.txt')
assert(vim.api.nvim_get_current_buf() == previous, 'No workspace mapping means no coincidentally matching cwd file')
config.workspaceRoots['review-task'] = root
links.file('review-task', 'same.txt')
assert(vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] == 'task workspace file')
local mapped = vim.api.nvim_get_current_buf()
assert(vim.uv.fs_symlink(unrelated, root .. '/outside'))
links.file('review-task', 'outside/same.txt')
assert(vim.api.nvim_get_current_buf() == mapped, 'Symlinks cannot escape the explicitly mapped task root')
links.file('review-task', '../same.txt')
assert(vim.api.nvim_get_current_buf() == mapped)
local system, argv = vim.system, nil
config.externalOpener = { 'viewer with spaces', '--new-window' }
vim.system = function(args, _, done) argv = args; done({ code = 0 }) end
links.external('https://example.com/review?q=one&two=three')
assert(vim.deep_equal(argv, { 'viewer with spaces', '--new-window', 'https://example.com/review?q=one&two=three' }))
argv = nil; links.external('https://user:secret@example.com'); links.external('javascript:alert(1)')
assert(not argv)
vim.system = system; config.workspaceRoots['review-task'] = nil; config.externalOpener = {}
require('humanlayer.artifacts').open = original_open
vim.cmd('lcd ' .. vim.fn.fnameescape(cwd))
vim.fn.delete(root, 'rf'); vim.fn.delete(unrelated, 'rf')
local action_callback
package.loaded['humanlayer.bridge'].request = function(_, _, done) action_callback = done end
local actions, context = require('humanlayer.task_actions'), vim.deepcopy(store.context)
actions.run('tasks.rename', { taskId = 'account-race', name = 'Pinned account' })
store.context.accountId = 'different'
action_callback(nil, { outcome = 'applied' })
store.context = context
assert(actions.uncertain[require('humanlayer.state_paths').scope(context) .. ':tasks.rename:account-race'], 'An identity change during a management request cannot remove the original account replay guard')
package.loaded['humanlayer.bridge'] = bridge
print('Phase 10 independent feedback, native rename cancellation, and task-scoped links passed')
