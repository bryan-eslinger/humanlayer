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
composer.send(buffer, 'normal')
assert(calls[#calls].params.mode == 'normal' and calls[#calls].params.text == text)
local sent_calls = #calls
composer.send(buffer, 'normal')
assert(#calls == sent_calls, 'Duplicate in-flight action must not dispatch twice')
vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { 'newer draft' })
send_callback(nil, { outcome = 'queued' })
assert(vim.api.nvim_buf_get_lines(buffer, 0, -1, false)[1] == 'newer draft', 'Success must not clear newer edits')
composer.send(buffer, 'interrupt')
assert(calls[#calls].params.mode == 'interrupt')
send_callback({ code = -32000 })
assert(vim.b[buffer].humanlayer_send_outcome == 'unknown')
local saved = require('humanlayer.drafts').list(context, 's1')[1]
assert(saved.text == 'newer draft' and saved.submitted == 'newer draft')
local select = vim.ui.select
vim.ui.select = function(_, _, callback) callback('Cancel') end
local count = #calls
composer.send(buffer, 'normal')
assert(#calls == count, 'Unknown sends require explicit confirmation and never replay')
vim.ui.select = select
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
store.identity(vim.tbl_extend('force', context, { accountId = 'other-account' }))
store.state = 'ready'
local before_send = #calls
composer.send(restored_buffer, 'normal')
assert(#calls == before_send, 'An old account draft must never send under a new account')
vim.api.nvim_buf_delete(restored_buffer, { force = true })
store.identity(context)
store.state = 'ready'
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
