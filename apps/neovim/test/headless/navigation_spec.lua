local store, views = require('humanlayer.store'), require('humanlayer.views')
local destinations, collections = require('humanlayer.pickers.destinations'), require('humanlayer.pickers.collections')
local helper = dofile(vim.env.HUMANLAYER_TEST_SPEC .. '/picker_helpers.lua')
local subscriptions, conversation = require('humanlayer.subscriptions'), require('humanlayer.conversation')
local calls = {}
vim.o.columns, vim.o.lines = 180, 50
store.identity({ accountId = 'navigation-user', organizationId = 'org', environment = 'local', apiOrigin = 'http://localhost:8700', syncOrigin = 'http://localhost:8888' })
store.state, store.stale = 'ready', false
store.entities = {
  ['project:nav-project'] = { kind = 'project', id = 'nav-project', name = 'Navigation project' },
  ['task:nav-task'] = { kind = 'task', id = 'nav-task', name = 'Navigation task', projectId = 'nav-project' },
  ['session:nav-a'] = { kind = 'session', id = 'nav-a', taskId = 'nav-task', name = 'First session', status = 'Running', queuedCount = 2 },
  ['session:nav-b'] = { kind = 'session', id = 'nav-b', taskId = 'nav-task', name = 'Second session', status = 'Idle', queuedCount = 0 },
}
package.loaded['humanlayer.bridge'] = {
  ensure = function() end, failed = function() error('Unexpected navigation failure') end,
  request = function(method, params, callback)
    calls[#calls + 1] = { method = method, params = params }
    if method == 'artifact.open' then
      callback(nil, { handle = 'nav-capture', taskId = 'nav-task', artifactId = params.artifactId, fileName = 'navigation.md', content = 'Captured navigation artifact' })
    else callback(nil, { subscriptionId = method .. (params.taskId or params.sessionId or ''), generation = 'navigation' }) end
  end,
}
subscriptions.ready = true
vim.cmd('tabnew')
local original = vim.api.nvim_get_current_win()
local unrelated = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_name(unrelated, 'unrelated-navigation-file')
vim.api.nvim_buf_set_lines(unrelated, 0, -1, false, { 'Keep ordinary editing intact' })
vim.api.nvim_win_set_cursor(original, { 1, 7 })
local tab = vim.api.nvim_get_current_tabpage()
local picker = destinations.open('sessions')
assert(vim.wait(1000, function() return type(picker.manager) == 'table' and picker.manager:num_results() == 2 end))
helper.preview(picker, 'Enter: reuse HumanLayer area')
helper.choose(picker, 'nav-a')
local history, first = vim.api.nvim_get_current_win(), conversation.buffers['nav-a']
assert(history ~= original and vim.api.nvim_win_get_buf(original) == unrelated, 'Never replace an unrelated editing window')
assert(vim.api.nvim_get_current_tabpage() == tab, 'Default selection must not create a tab')
store.conversations['nav-a'].entities = {
  nav_message = { id = 'nav_message', order = 1, kind = 'message', role = 'assistant', state = 'persisted', parentToolUseId = vim.NIL, text = 'First line\nSecond line\nThird line' },
  nav_tool = { id = 'nav_tool', order = 2, kind = 'toolCall', toolUseId = 'nav-tool', name = 'Read', inputText = 'Full tool text', state = 'persisted', parentToolUseId = vim.NIL },
}
conversation.render('nav-a')
local projection = require('humanlayer.transcript_view').projections[first]
local fold = assert(projection.folds[1])
vim.api.nvim_win_set_cursor(history, { fold.first, 0 }); vim.cmd('normal! zo')
vim.api.nvim_win_set_cursor(history, { projection.starts.nav_message + 2, 1 })
local cursor = vim.api.nvim_win_get_cursor(history)
require('humanlayer.markdown').toggle(first)
local source_mode = vim.b[first].humanlayer_source
assert(source_mode == true, 'Round-trip test must exercise actual Markdown source mode')
local draft = require('humanlayer.composer').open('nav-a')
vim.api.nvim_buf_set_lines(draft, 0, -1, false, { 'Preserved navigation draft' })
vim.api.nvim_set_current_win(history)
picker = destinations.open('sessions'); helper.choose(picker, 'nav-b')
assert(vim.api.nvim_get_current_win() == history, 'Session switch reuses associated HumanLayer history')
assert(not subscriptions.sessions['nav-a'] and subscriptions.sessions['nav-b'], 'Hidden draft/history do not retain old followers')
picker = destinations.open('sessions'); helper.choose(picker, 'nav-a')
assert(vim.api.nvim_get_current_win() == history and vim.api.nvim_get_current_buf() == first)
assert(vim.deep_equal(vim.api.nvim_win_get_cursor(history), cursor), 'Session round trip restores reading anchor')
assert(vim.fn.foldclosed(fold.first) == -1, 'Session round trip restores deliberately opened activity')
assert(vim.b[first].humanlayer_source == source_mode, 'Source mode belongs to retained buffer')
assert(vim.api.nvim_buf_get_lines(draft, 0, -1, false)[1] == 'Preserved navigation draft')
require('humanlayer.composer').open('nav-a')
assert(vim.api.nvim_get_current_buf() == draft, 'The retained draft is reused without text or undo replacement')
local repurposed = vim.api.nvim_get_current_win()
vim.api.nvim_win_set_buf(repurposed, unrelated)
views.session('nav-b')
assert(vim.api.nvim_win_is_valid(repurposed) and vim.api.nvim_win_get_buf(repurposed) == unrelated, 'A repurposed draft window must not be closed or overwritten')
views.session('nav-a')
vim.api.nvim_set_current_win(history)
local windows = #vim.api.nvim_tabpage_list_wins(0)
picker = destinations.open('sessions'); helper.choose(picker, 'nav-b', 'select_horizontal')
assert(#vim.api.nvim_tabpage_list_wins(0) == windows + 1)
assert(vim.api.nvim_win_get_buf(history) == first and subscriptions.sessions['nav-a'] and subscriptions.sessions['nav-b'])
windows = #vim.api.nvim_tabpage_list_wins(0)
picker = destinations.open('sessions'); helper.choose(picker, 'nav-a', 'select_vertical')
assert(#vim.api.nvim_tabpage_list_wins(0) == windows + 1)
local tabs = #vim.api.nvim_list_tabpages()
picker = destinations.open('sessions'); helper.choose(picker, 'nav-b', 'select_tab')
assert(#vim.api.nvim_list_tabpages() == tabs + 1 and vim.api.nvim_get_current_tabpage() ~= tab)
assert(not subscriptions.sessions['nav-a'] and subscriptions.sessions['nav-b'], 'Only current-tab sessions follow after tab opening')
vim.api.nvim_set_current_tabpage(tab)
assert(vim.wait(1000, function() return subscriptions.sessions['nav-a'] ~= nil end))
assert(vim.api.nvim_win_get_buf(original) == unrelated and vim.deep_equal(vim.api.nvim_win_get_cursor(original), { 1, 7 }))
picker = destinations.open('projects'); helper.choose(picker, 'nav-project')
picker = require('telescope.actions.state').get_current_picker(vim.api.nvim_get_current_buf())
helper.choose(picker, 'nav-task')
picker = require('telescope.actions.state').get_current_picker(vim.api.nvim_get_current_buf())
helper.choose(picker, 'nav-a')
assert(vim.api.nvim_get_current_buf() == first, 'Project/task drill-down opens a native session without the tree')
picker = destinations.open('sessions')
assert(vim.wait(1000, function() return type(picker.manager) == 'table' and picker.manager:num_results() == 2 end))
store.stale = true
helper.choose(picker, 'nav-b')
assert(vim.api.nvim_buf_is_valid(picker.prompt_bufnr), 'Stale picker blocks activation instead of opening cached destination')
store.stale = false
store.entities['session:nav-b'] = nil
helper.choose(picker, 'nav-b')
assert(vim.api.nvim_buf_is_valid(picker.prompt_bufnr), 'Deleted result is revalidated even before a finder refresh')
require('telescope.actions').close(picker.prompt_bufnr)
vim.wait(20, function() return false end)

local function count(method)
  local total = 0; for _, call in ipairs(calls) do if call.method == method then total = total + 1 end end; return total
end
local opens = count('artifact.open')
picker = destinations.open('artifacts', 'nav-task')
store.artifacts['nav-task'] = { stale = false, entities = { { id = 'nav-artifact', fileName = 'navigation.md' } } }
store.changed()
assert(count('artifact.open') == opens, 'Destination previews must not preload artifact bodies')
helper.preview(picker, 'Captured content opens only after selection')
helper.choose(picker, 'nav-artifact')
assert(count('artifact.open') == opens + 1 and vim.b.humanlayer_artifact.artifactId == 'nav-artifact')
picker = destinations.open('changes', 'nav-task')
store.diffs['nav-task'] = { stale = false, availability = 'versions', files = { { id = 'nav-file', repoId = 'nav-repo', path = 'src/navigation.lua' } } }
store.changed()
helper.preview(picker, 'not a full repository snapshot')
assert(count('diff.open') == 0, 'Changed-file previews use metadata only')
helper.choose(picker, 'nav-file')
assert(count('diff.open') == 1 and vim.api.nvim_buf_get_name(0):find('humanlayer://diff/'))
picker = collections.open('threads', 'nav-task')
store.reviews['nav-task'] = { stale = false, entities = {
  { id = 'nav-thread', location = 'navigation.md:2', context = 'Captured context', excerpt = 'Selected text', text = 'Review this navigation', replies = {}, resolved = false },
} }
store.changed()
helper.preview(picker, 'Review this navigation')
helper.choose(picker, 'nav-thread')
assert((vim.b.humanlayer_thread_rows or {})[vim.api.nvim_win_get_cursor(0)[1]].id == 'nav-thread', 'Thread selection targets its native review row')
picker = collections.open('queues'); helper.choose(picker, 'nav-a')
assert(vim.b.humanlayer_queue_session == 'nav-a', 'Queue selection opens its independent native queue')

local drafts, paths = require('humanlayer.drafts'), require('humanlayer.state_paths')
local saved = drafts.new(store.context, 'nav-a')
saved.text, saved.submitted, saved.outcome = 'Recover unconfirmed navigation text', 'Unconfirmed exact submission', 'unknown'
assert(drafts.save(saved))
local root = paths.drafts(store.context, 'nav-a')
local corrupt = string.rep('c', 64) .. '.json'
local unknown = string.rep('d', 64) .. '.json'
vim.fn.writefile({ '{corrupt' }, root .. '/' .. corrupt)
vim.fn.writefile({ vim.json.encode({ schemaVersion = 999, kind = 'message', id = unknown:sub(1, -6), draftId = 'unsupported', time = 1, payload = { text = 'Preserve unsupported text' } }) }, root .. '/' .. unknown)
local rows = collections.drafts()
local unconfirmed, issues = nil, 0
for _, row in ipairs(rows) do
  if row.record and row.record.id == saved.parent then unconfirmed = row end
  if row.issue then issues = issues + 1 end
end
assert(unconfirmed and unconfirmed.display:find('Unconfirmed') and issues == 2, 'Uncertain, unknown-version, and corrupt drafts all remain visible')
picker = collections.open('drafts')
helper.choose(picker, root .. '/' .. corrupt)
assert(not vim.bo.modifiable and table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n'):find(corrupt, 1, true))
picker = collections.open('drafts'); helper.choose(picker, unconfirmed.value)
assert(vim.api.nvim_buf_get_lines(0, 0, -1, false)[1] == saved.text and vim.b.humanlayer_send_outcome == 'unknown')
assert(vim.fn.readfile(root .. '/' .. corrupt)[1] == '{corrupt', 'Diagnostic opening never changes an original revision')
assert(count('session.sendPrompt') == 0 and count('queue.write') == 0 and count('request.respond') == 0 and count('review.resolve') == 0, 'Navigation/recovery never mutates remote work')
picker = collections.open('actions')
helper.preview(picker, 'Find tasks')
require('telescope.actions').close(picker.prompt_bufnr)
vim.wait(20, function() return false end)
for key in pairs(subscriptions.interests) do assert(not key:match('^picker:'), 'Every closed picker releases its overview interest') end
local request_drafts = require('humanlayer.drafts').list(store.context, 'request:nav-a')
assert(not next(request_drafts))
print('Phase 7 real Telescope destinations, previews, split/tab placement, attention, and recovery checks passed')
