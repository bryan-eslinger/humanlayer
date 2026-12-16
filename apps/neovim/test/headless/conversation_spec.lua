local store = require('humanlayer.store')
local subscriptions = require('humanlayer.subscriptions')
local conversation = require('humanlayer.conversation')
for _, buffer in pairs(conversation.buffers) do vim.api.nvim_buf_delete(buffer, { force = true }) end
vim.wait(10)
local fixture = vim.json.decode(table.concat(vim.fn.readfile(vim.env.HUMANLAYER_TEST_CONVERSATION), '\n'))
local calls, send_callback, generation = {}, nil, 0
local fake = {
  ensure = function() end,
  failed = function() error('Unexpected bridge failure') end,
  request = function(method, params, callback)
    table.insert(calls, { method = method, params = params })
    if method == 'session.open' then
      generation = generation + 1
      callback(nil, { subscriptionId = fixture.subscriptionId, generation = tostring(generation) })
    elseif method == 'session.sendPrompt' then send_callback = callback
    elseif method == 'session.interrupt' then callback(nil, { outcome = 'applied' })
    else callback(nil, { subscriptionId = 'overview', generation = 'overview' }) end
  end,
}
package.loaded['humanlayer.bridge'] = fake
local context = { accountId = 'conversation-user', organizationId = 'org', environment = 'local', apiOrigin = 'http://localhost:8700', syncOrigin = 'http://localhost:8888' }
store.identity(context)
store.state = 'ready'
local transcript = conversation.open('s1')
fixture.generation = tostring(generation)
local publish = dofile(vim.env.HUMANLAYER_TEST_SPEC .. '/conversation_transfer.lua')
fixture.entities[4].text = string.rep('large result\n', 10000)
publish(fixture)
assert(#vim.api.nvim_buf_get_lines(transcript, 0, -1, false) > 10000, 'Folded tool results must already be searchable')
local composer = require('humanlayer.composer')
local buffer = composer.open('s1')
assert(buffer and vim.bo[buffer].buftype == 'acwrite')
local history_window, draft_window = vim.fn.win_findbuf(transcript)[1], vim.fn.win_findbuf(buffer)[1]
assert(history_window and draft_window and history_window ~= draft_window)
assert(vim.api.nvim_win_get_position(history_window)[1] < vim.api.nvim_win_get_position(draft_window)[1], 'History must be above the separate draft')
assert(vim.wo[draft_window].winbar:find(':w sends/queues; :w! interrupts and sends', 1, true), 'Explain write semantics before the first submission')
local before_edit = #calls
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('ifirst<CR>second<Esc>', true, false, true), 'xt', false)
assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), { 'first', 'second' }), 'Enter inserts a newline; Esc leaves insert mode')
assert(#calls == before_edit, 'Ordinary editing never dispatches')
assert(vim.fn.maparg('<CR>', 'i') == '' and vim.fn.maparg('<Esc>', 'i') == '')
vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { '  multiline draft', '', 'trailing spaces  ', '' })
vim.wait(20)
assert(composer.persist(buffer))
local text = table.concat(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), '\n')
local tick = vim.api.nvim_buf_get_changedtick(buffer)
require('humanlayer.views').content(transcript)
local undo = vim.api.nvim_buf_call(buffer, vim.fn.undotree)
local win = vim.api.nvim_get_current_win()
local row
for number, id in pairs(conversation.rows.s1) do if id == 'message-2' then row = number; break end end
vim.api.nvim_win_set_cursor(win, { row, 0 })
local cursor = vim.api.nvim_win_get_cursor(win)
local viewport = vim.api.nvim_win_call(win, vim.fn.winsaveview)
local changes = {}
vim.api.nvim_buf_attach(transcript, false, { on_lines = function(_, _, _, first, last, new_last)
  table.insert(changes, { first, last, new_last })
end })
table.insert(fixture.entities, { id = 'message-3', kind = 'message', order = 5, role = 'assistant', text = 'persisted update', parentToolUseId = vim.NIL, state = 'persisted' })
publish(fixture)
assert(vim.deep_equal(cursor, vim.api.nvim_win_get_cursor(win)), 'Streaming must preserve a history reader cursor')
assert(vim.api.nvim_win_call(win, vim.fn.winsaveview).topline == viewport.topline, 'Streaming must preserve the history viewport')
assert(vim.api.nvim_buf_get_changedtick(buffer) == tick)
assert(vim.deep_equal(undo, vim.api.nvim_buf_call(buffer, vim.fn.undotree)), 'Streaming must not edit composer undo history')
assert(changes[#changes][1] > 0, 'Append streaming must not rewrite the entire transcript')
local p = require('humanlayer.transcript_view').projections[transcript]
vim.api.nvim_win_set_cursor(win, { p.folds[1].first, 0 })
assert(vim.fn.foldclosed(p.folds[1].first) == p.folds[1].first)
vim.cmd('normal! zo')
assert(#vim.api.nvim_buf_get_lines(transcript, 0, -1, false) > 10000)
assert(vim.api.nvim_buf_get_changedtick(buffer) == tick)
vim.cmd('normal! zc')
assert(vim.fn.foldclosed(p.folds[1].first) == p.folds[1].first)
vim.api.nvim_buf_call(buffer, function() vim.cmd('write') end)
assert(calls[#calls].params.mode == 'normal' and calls[#calls].params.text == text)
local sent_calls = #calls
vim.api.nvim_buf_call(buffer, function() vim.cmd('write!') end)
assert(#calls == sent_calls, 'Duplicate in-flight action must not dispatch twice')
vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { 'newer draft' })
send_callback(nil, { outcome = 'queued' })
assert(vim.api.nvim_buf_get_lines(buffer, 0, -1, false)[1] == 'newer draft', 'Success must not clear newer edits')
vim.api.nvim_buf_call(buffer, function() vim.cmd('write!') end)
assert(calls[#calls].params.mode == 'interrupt')
local frozen = vim.deepcopy(composer.entries[buffer].draft.submission)
assert(frozen and frozen.mode == 'interrupt' and frozen.id and frozen.revision, 'Freeze local submission identity before dispatch')
send_callback({ code = -32000 })
assert(vim.b[buffer].humanlayer_send_outcome == 'unknown')
local saved = require('humanlayer.drafts').list(context, 's1')[1]
assert(saved.text == 'newer draft' and saved.submitted == 'newer draft')
assert(vim.deep_equal(saved.submission, frozen))
local select = vim.ui.select
vim.ui.select = function(_, _, callback) callback('Cancel') end
local count = #calls
composer.send(buffer, 'normal')
assert(#calls == count, 'Unknown sends require explicit confirmation and never replay')
vim.ui.select = select
local before_stop = #calls
vim.api.nvim_buf_call(buffer, function() vim.cmd('HumanLayerStop') end)
assert(#calls == before_stop + 1 and calls[#calls].method == 'session.interrupt')
assert(vim.deep_equal(calls[#calls].params, { sessionId = 's1', confirmed = true }), 'Stop must carry no draft, queue, or delivery payload')
assert(table.concat(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), '\n') == 'newer draft')
subscriptions.disconnected()
subscriptions.connected()
assert(calls[#calls].method == 'session.open', 'Reconnect restores detail interest')
assert(vim.api.nvim_buf_get_lines(buffer, 0, -1, false)[1] == 'newer draft')
assert(not subscriptions.sessions.s1.pending)
fixture.generation = tostring(generation)
publish(fixture)
local before_gap = generation
subscriptions.session_event({ sessionId = 's1', subscriptionId = fixture.subscriptionId, generation = fixture.generation, seq = store.conversations.s1.seq + 2, kind = 'commit', updateId = 'gap' })
assert(generation == before_gap + 1 and store.conversations.s1.stale)
assert(store.session_event(fixture) == 'ignored', 'Old generations must not alter a restored conversation')
require('humanlayer.views').content(buffer)
assert(#vim.fn.win_findbuf(transcript) == 0, 'Transcript is hidden, not wiped')
assert(subscriptions.sessions.s1, 'Displayed composer retains detail interest when transcript is hidden')
vim.api.nvim_buf_delete(transcript, { force = true })
assert(subscriptions.sessions.s1, 'Composer retains the session when transcript is wiped')
vim.api.nvim_buf_delete(buffer, { force = true })
vim.wait(10)
assert(not subscriptions.sessions.s1 and calls[#calls].method == 'session.close', 'Wiping the final view must release detail interest')
store.state = 'ready'
local restored_buffer = composer.open('s1')
assert(vim.api.nvim_buf_get_lines(restored_buffer, 0, -1, false)[1] == 'newer draft')
assert(vim.b[restored_buffer].humanlayer_send_outcome == 'unknown')
local reopened_calls = #calls
assert(composer.open('s1') == restored_buffer)
assert(#calls == reopened_calls, 'Hide/reopen must not submit restored text')
store.identity(vim.tbl_extend('force', context, { accountId = 'other-account' }))
store.state = 'ready'
local before_send = #calls
composer.send(restored_buffer, 'normal')
assert(#calls == before_send, 'An old account draft must never send under a new account')
vim.api.nvim_buf_call(restored_buffer, function() vim.cmd('HumanLayerStop') end)
assert(#calls == before_send, 'An old account draft must not stop a session under a new account')
vim.api.nvim_buf_delete(restored_buffer, { force = true })
store.identity(context)
store.state = 'ready'
store.stale = false
local failed_buffer = composer.open('save-failure')
vim.api.nvim_buf_set_lines(failed_buffer, 0, -1, false, { 'never send an unsaved prompt' })
local original_save = require('humanlayer.drafts').save
require('humanlayer.drafts').save = function() return nil end
local before_failed = #calls
composer.send(failed_buffer, 'normal')
assert(#calls == before_failed, 'Failed persistence must prevent dispatch')
vim.api.nvim_buf_delete(failed_buffer, { force = true })
require('humanlayer.drafts').save = original_save
local rescued = composer.open('save-failure')
assert(vim.api.nvim_buf_get_lines(rescued, 0, -1, false)[1] == 'never send an unsaved prompt', 'A failed save during wipe must retain an in-memory recovery copy')
vim.api.nvim_buf_delete(rescued, { force = true })

local rejected_buffer = composer.open('phase3-rejected')
vim.api.nvim_buf_set_lines(rejected_buffer, 0, -1, false, { 'keep rejected text' })
vim.api.nvim_buf_call(rejected_buffer, function() vim.cmd('write') end)
send_callback(nil, { outcome = 'rejected' })
assert(vim.b[rejected_buffer].humanlayer_send_outcome == 'rejected' and vim.bo[rejected_buffer].modified)
assert(require('humanlayer.drafts').list(context, 'phase3-rejected')[1].text == 'keep rejected text')
assert(not composer.entries[rejected_buffer].draft.submitted, 'Known rejection does not need an uncertain-send confirmation')
vim.api.nvim_buf_call(rejected_buffer, function() vim.cmd('write!') end)
assert(calls[#calls].params.mode == 'interrupt')
send_callback(nil, { outcome = 'continued' })
assert(vim.api.nvim_buf_get_lines(rejected_buffer, 0, -1, false)[1] == '' and not vim.bo[rejected_buffer].modified)
local last_send = #calls
vim.api.nvim_buf_call(rejected_buffer, function() vim.cmd('write') end)
assert(#calls == last_send, 'Writing an empty accepted draft never resends')
vim.api.nvim_buf_set_lines(rejected_buffer, 0, -1, false, { 'same text, newer buffer version' })
vim.api.nvim_buf_call(rejected_buffer, function() vim.cmd('write') end)
vim.api.nvim_buf_set_lines(rejected_buffer, 0, -1, false, { 'intervening edit' })
vim.api.nvim_buf_set_lines(rejected_buffer, 0, -1, false, { 'same text, newer buffer version' })
send_callback(nil, { outcome = 'queued' })
assert(vim.api.nvim_buf_get_lines(rejected_buffer, 0, -1, false)[1] == 'same text, newer buffer version', 'Equal text with a newer changedtick is not the accepted submitted version')
last_send = #calls
vim.api.nvim_buf_delete(rejected_buffer, { force = true })
local ordinary = vim.api.nvim_create_buf(true, false)
vim.api.nvim_set_current_buf(ordinary)
local destination = vim.fn.tempname()
vim.api.nvim_buf_set_lines(ordinary, 0, -1, false, { 'ordinary file' })
vim.cmd('write ' .. vim.fn.fnameescape(destination))
assert(vim.fn.readfile(destination)[1] == 'ordinary file' and #calls == last_send, 'Unrelated writes retain ordinary file semantics')
vim.fn.delete(destination)
vim.api.nvim_buf_delete(ordinary, { force = true })

local paths, drafts = require('humanlayer.state_paths'), require('humanlayer.drafts')
local legacy = { version = 1, id = paths.id(), draftId = paths.id(), time = 1, text = 'legacy composer text' }
local legacy_path = paths.drafts(context, 'phase3-legacy') .. '/' .. legacy.id .. '.json'
local legacy_bytes = vim.json.encode(legacy)
vim.fn.writefile({ legacy_bytes }, legacy_path, 'b')
local before_restore = vim.tbl_count(vim.tbl_filter(function(call) return call.method == 'session.sendPrompt' end, calls))
local legacy_buffer = composer.open('phase3-legacy')
assert(vim.api.nvim_buf_get_lines(legacy_buffer, 0, -1, false)[1] == legacy.text)
assert(composer.persist(legacy_buffer) and composer.entries[legacy_buffer].draft.parent == legacy.id, 'Production restore must not rewrite an unchanged legacy draft')
local legacy_record = drafts.list(context, 'phase3-legacy')[1]
local branch_a, branch_b = drafts.new(context, 'phase3-legacy', legacy_record), drafts.new(context, 'phase3-legacy', legacy_record)
branch_a.text, branch_b.text = 'concurrent A', 'concurrent B'
assert(drafts.save(branch_a) and drafts.save(branch_b))
vim.api.nvim_buf_delete(legacy_buffer, { force = true })
local original_select, selected = vim.ui.select, false
vim.ui.select = function(records, _, callback)
  assert(#records == 2, 'Production restore must offer both concurrent heads')
  selected = true
  callback(records[1])
end
legacy_buffer = composer.open('phase3-legacy')
vim.ui.select = original_select
assert(selected and legacy_buffer == nil, 'Concurrent restore chooses explicitly through its callback')
assert(table.concat(vim.fn.readfile(legacy_path, 'b'), '\n') == legacy_bytes)
assert(vim.tbl_count(vim.tbl_filter(function(call) return call.method == 'session.sendPrompt' end, calls)) == before_restore, 'Legacy/current/concurrent restoration must never dispatch')
for candidate, entry in pairs(composer.entries) do
  if entry.id == 'phase3-legacy' then vim.api.nvim_buf_delete(candidate, { force = true }) end
end

local prior_bridge = package.loaded['humanlayer.bridge']
package.loaded['humanlayer.bridge'] = nil
local real_bridge = require('humanlayer.bridge')
local late_callback, finished, timeout = nil, 0, nil
real_bridge.child = { request = function(_, _, callback) late_callback = callback; return true end }
local new_timer = vim.uv.new_timer
vim.uv.new_timer = function() return { start = function(_, _, _, callback) timeout = callback end, stop = function() end, close = function() end } end
real_bridge.request('session.sendPrompt', {}, function(err) assert(err); finished = finished + 1 end)
vim.uv.new_timer = new_timer
timeout()
vim.wait(20)
assert(finished == 1, 'A timed-out mutation must complete as uncertain')
late_callback(nil, { outcome = 'queued' })
vim.wait(20)
assert(finished == 1, 'Late success must not clear a retained uncertain draft')
real_bridge.child = nil
real_bridge.failed({ code = -32002 })
assert(real_bridge.blocked and not real_bridge.timer and real_bridge.attempts == 0 and store.state == 'incompatible', 'Protocol mismatch must stop instead of restarting')
package.loaded['humanlayer.bridge'] = prior_bridge
