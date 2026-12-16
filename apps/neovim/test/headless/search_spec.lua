local store, subscriptions = require('humanlayer.store'), require('humanlayer.subscriptions')
local content, conversation = require('humanlayer.pickers.content'), require('humanlayer.conversation')
local calls, starts = {}, {}
store.identity({ accountId = 'search-user', organizationId = 'org', environment = 'local', apiOrigin = 'http://localhost:8700', syncOrigin = 'http://localhost:8888' })
store.state, store.stale, subscriptions.ready = 'ready', false, true
store.entities = {
  ['task:search-task'] = { kind = 'task', id = 'search-task', name = 'Search task' },
  ['session:search-session'] = { kind = 'session', id = 'search-session', taskId = 'search-task', name = 'Search session', status = 'Idle' },
}
local root = vim.fn.tempname()
vim.fn.mkdir(root, 'p', 448)
local old, new = 'old\nneedle base\n', 'new\nsecond\nneedle captured\n'
vim.fn.writefile(vim.split(old, '\n', { plain = true }), root .. '/old', 'b')
vim.fn.writefile(vim.split(new, '\n', { plain = true }), root .. '/new', 'b')
package.loaded['humanlayer.bridge'] = {
  ensure = function() end,
  request = function(method, params, callback)
    calls[#calls + 1] = { method = method, params = params }
    if method == 'search.start' then starts[#starts + 1] = params
    elseif method == 'search.open' then
      if params.kind == 'artifact' then
        callback(nil, { handle = params.captureId, taskId = 'search-task', artifactId = 'search-artifact', fileName = 'search.md', content = 'emoji \240\159\152\128\nneedle artifact', displayByte = #'emoji \240\159\152\128\n' }); return
      end
      callback(nil, { handle = params.captureId, taskId = 'search-task', repoId = 'repo', path = 'search.lua', versionId = 'v1', oldHash = vim.fn.sha256(old), newHash = vim.fn.sha256(new), oldPath = root .. '/old', newPath = root .. '/new' }); return
    end
    callback(nil, { subscriptionId = method, generation = 'search-generation' })
  end,
}
vim.o.ignorecase, vim.o.smartcase = true, true
assert(not content.case_sensitive('needle') and content.case_sensitive('Needle'))
vim.o.ignorecase = false
assert(content.case_sensitive('needle'))
vim.o.ignorecase = true
local function begin(source)
  local picker = content.open(source, 'search-task')
  picker:set_prompt('needle')
  local before = #starts
  assert(vim.wait(2000, function() return #starts > before and starts[#starts].text == 'needle' end), 'Real Telescope prompt must dispatch debounced literal search')
  return picker, starts[#starts], content.active[starts[#starts].owner]
end
local function publish(query, seq, hits, coverage)
  content.event({ owner = query.owner, generation = query.generation, seq = seq, hits = hits, coverage = coverage or 'complete', detail = 'Some captures unavailable; narrow the search' })
end
local function choose(picker, hit)
  assert(vim.wait(2000, function() return type(picker.manager) == 'table' and picker.manager:num_results() == 1 end), 'Literal hits must not be fuzzy filtered again')
  picker:set_selection(picker:get_row(1))
  assert(require('telescope.actions.state').get_selected_entry().value == hit)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<Esc>', true, false, true), 'xt', false)
  require('telescope.actions').select_default(picker.prompt_bufnr)
  vim.wait(40, function() return false end)
end
local picker, query, entry = begin('conversation')
assert(query.scope == 'task' and query.taskId == 'search-task' and not query.caseSensitive)
local hit = { origin = 'saved', excerpt = 'needle tool', target = { kind = 'event', taskId = 'search-task', sessionId = 'search-session', eventId = 'search-tool', field = 'inputText', startByte = #'prefix \240\159\152\128\n', endByte = #'prefix \240\159\152\128\nneedle' } }
publish({ owner = query.owner, generation = query.generation - 1 }, 1, { hit })
assert(#entry.hits == 0, 'Obsolete query generation must be ignored')
publish(query, 1, { hit }, 'partial')
assert(entry.coverage == 'partial' and picker.results_title:find('task / conversation / partial', 1, true))
conversation.open('search-session', false)
store.conversations['search-session'] = store.conversations['search-session'] or { entities = {}, stale = false, loading = false }
store.conversations['search-session'].entities = {
  ['search-tool'] = { id = 'search-tool', order = 1, kind = 'toolCall', name = 'Read', toolUseId = 'search-tool-use', inputText = 'prefix \240\159\152\128\nneedle tool', state = 'persisted', parentToolUseId = vim.NIL },
}
choose(picker, hit)
local buf, win = conversation.buffers['search-session'], vim.api.nvim_get_current_win()
local expected = require('humanlayer.transcript').resolve(require('humanlayer.transcript_view').projections[buf], 'search-tool', 'inputText', hit.target.startByte)
assert(vim.deep_equal(vim.api.nvim_win_get_cursor(win), expected) and vim.fn.foldclosed(expected[1]) == -1, 'Event hit resolves original UTF-8 source and reveals its native activity fold')
assert(not content.active[query.owner] and not subscriptions.interests[query.owner], 'Selection cancels and releases picker ownership')

picker, query, entry = begin('artifacts')
hit = { origin = 'captured', label = 'search.md', excerpt = 'needle artifact', target = { kind = 'artifact', taskId = 'search-task', captureId = 'search-capture', startByte = 14, endByte = 20 } }
publish(query, 1, { hit })
choose(picker, hit)
assert(vim.b.humanlayer_artifact.handle == 'search-capture' and vim.deep_equal(vim.api.nvim_win_get_cursor(0), { 2, 0 }), 'Artifact result opens retained capture rather than latest content')

picker, query, entry = begin('code')
hit = { origin = 'captured', label = 'search.lua', excerpt = 'needle captured', target = { kind = 'diff', taskId = 'search-task', captureId = 'search-diff-capture', side = 'old', line = 2 } }
publish(query, 1, { hit })
choose(picker, hit)
assert(vim.b.humanlayer_comparison.handle == 'search-diff-capture' and vim.b.humanlayer_side == 'old', 'Diff hit opens exact captured old side')
assert(vim.api.nvim_win_get_cursor(0)[1] == 2)

picker, query, entry = begin('conversation')
local before = #starts
local toggle = vim.fn.maparg('<C-a>', 'n', false, true)
toggle.callback()
assert(vim.wait(2000, function() return #starts > before end) and starts[#starts].scope == 'accessible', 'Broader scope must be explicit')
local latest = starts[#starts]
publish(query, 2, { hit })
assert(#entry.hits == 0, 'Scope changes invalidate previous results')
publish(latest, 1, {}, 'unavailable')
assert(entry.coverage == 'unavailable' and picker.prompt_title:find('captures unavailable', 1, true), 'No-hit failures must still expose incomplete coverage')
subscriptions.epoch = subscriptions.epoch + 1
publish(latest, 2, { hit })
assert(#entry.hits == 0, 'Reconnect invalidates old search replies')
require('telescope.actions').close(picker.prompt_bufnr)
vim.wait(40, function() return false end)
assert(not content.active[latest.owner] and not subscriptions.interests[latest.owner])
publish(latest, 3, { hit })
for _, call in ipairs(calls) do
  assert(not call.method:match('send') and not call.method:match('write') and not call.method:match('respond') and not call.method:match('resolve'), 'Search must never mutate backend state')
end
vim.fn.delete(root, 'rf')
print('Phase 8 real Telescope query, coverage, generation, cancellation, and exact source target checks passed')
