local store = require('humanlayer.store')
local subscriptions = require('humanlayer.subscriptions')
local conversation = require('humanlayer.conversation')
local view = require('humanlayer.transcript_view')
local calls, generation = {}, 0
package.loaded['humanlayer.bridge'] = {
  ensure = function() end,
  failed = function() error('Unexpected stream bridge failure') end,
  request = function(method, params, callback)
    calls[#calls + 1] = { method = method, params = params }
    if method == 'session.open' then generation = generation + 1 end
    callback(nil, { subscriptionId = 'stream-reader', generation = tostring(generation) })
  end,
}
vim.cmd('tabnew')
subscriptions.ready = true
subscriptions.reconcile_sessions()
local buffer = conversation.open('stream-reader')
local function event(part)
  local detail = store.conversations['stream-reader']
  return store.session_event(vim.tbl_extend('force', part, {
    sessionId = 'stream-reader', subscriptionId = 'stream-reader', generation = tostring(generation), seq = detail.seq + 1,
  }))
end
local updates = 0
local function transfer(patches, mode, commit)
  updates = updates + 1
  local id = 'stream-update-' .. updates
  assert(event({ kind = 'begin', updateId = id, count = #patches, mode = mode, coverage = { history = 'complete', live = 'ready', incomplete = true } }) == 'staged')
  for index, patch in ipairs(patches) do
    local data, offset = vim.json.encode(patch), 0
    while offset < #data do
      local last = math.min(offset + 24000, #data)
      while last < #data and data:byte(last + 1) >= 128 and data:byte(last + 1) < 192 do last = last - 1 end
      local result = event({ kind = 'chunk', updateId = id, index = index, offset = offset, data = data:sub(offset + 1, last), complete = last == #data })
      if result == 'gap' then return result end
      offset = last
    end
  end
  if commit ~= false then return event({ kind = 'commit', updateId = id }) end
end
local base = { parentToolUseId = vim.NIL, state = 'persisted' }
transfer({
  vim.tbl_extend('force', base, { id = 'old', order = 1, kind = 'message', role = 'user', text = 'History reader' }),
  vim.tbl_extend('force', base, { id = 'tool', order = 2, kind = 'toolCall', toolUseId = 'call', name = 'Read', inputText = '{}' }),
  vim.tbl_extend('force', base, { id = 'result', order = 3, kind = 'toolResult', toolUseId = 'call', text = string.rep('folded output' .. string.char(10), 10000) }),
  vim.tbl_extend('force', base, { id = 'live', order = 4, kind = 'message', role = 'assistant', state = 'partial', text = 'é' }),
}, 'snapshot')
vim.wait(20)
local first = vim.api.nvim_get_current_win()
vim.api.nvim_win_set_cursor(first, { view.projections[buffer].message_starts[1], 0 })
vim.cmd('normal! zt')
local first_cursor, first_top = vim.api.nvim_win_get_cursor(first), vim.fn.winsaveview().topline
vim.cmd('vsplit')
local follower = vim.api.nvim_get_current_win()
vim.api.nvim_win_set_cursor(follower, { vim.api.nvim_buf_line_count(buffer), 0 })
local draft = vim.api.nvim_create_buf(true, false)
vim.cmd('botright split')
vim.api.nvim_win_set_buf(0, draft)
vim.api.nvim_buf_set_lines(draft, 0, -1, false, { 'Typing elsewhere' })
local focus, tick = vim.api.nvim_get_current_win(), vim.api.nvim_buf_get_changedtick(draft)
local renders, durations = 0, {}
local original = view.apply
view.apply = function(...)
  if select(1, ...) ~= buffer then return original(...) end
  local started = vim.uv.hrtime()
  renders = renders + 1
  original(...)
  durations[#durations + 1] = (vim.uv.hrtime() - started) / 1000000
end
local expected = 2
for _ = 1, 10 do
  assert(transfer({ { kind = 'append', id = 'live', expectedBytes = expected, text = '世界' .. string.char(10) } }, 'changes') == 'applied')
  expected = expected + 7
end
assert(renders == 0, 'Incoming commits must schedule, not synchronously render per token')
vim.wait(20)
assert(renders == 1, 'Only one pending render per transcript')
local burst_renders, burst_duration = renders, durations[1]
assert(vim.api.nvim_get_current_win() == focus and vim.api.nvim_buf_get_changedtick(draft) == tick, 'Output never steals focus or edits another split')
assert(vim.deep_equal(vim.api.nvim_win_get_cursor(first), first_cursor))
assert(vim.api.nvim_win_call(first, vim.fn.winsaveview).topline == first_top)
assert(vim.api.nvim_win_get_cursor(follower)[1] == vim.api.nvim_buf_line_count(buffer), 'End reader follows independently')
vim.api.nvim_win_set_cursor(follower, { first_cursor[1], 0 })
transfer({ { kind = 'append', id = 'live', expectedBytes = expected, text = 'paused\n' } }, 'changes')
expected = expected + 7
vim.wait(20)
assert(vim.api.nvim_win_get_cursor(follower)[1] == first_cursor[1], 'Moving back stops following')
vim.api.nvim_win_set_cursor(follower, { vim.api.nvim_buf_line_count(buffer), 0 })
transfer({ { kind = 'append', id = 'live', expectedBytes = expected, text = 'resumed\n' } }, 'changes')
expected = expected + 8
vim.wait(20)
assert(vim.api.nvim_win_get_cursor(follower)[1] == vim.api.nvim_buf_line_count(buffer), 'Returning to the end resumes following')
local fold = view.projections[buffer].folds[1]
assert(vim.api.nvim_win_call(first, function() return vim.fn.foldclosed(fold.first) end) == fold.first)
local large_result = store.conversations['stream-reader'].entities.result
for index = 1, 12 do
  local replacement = vim.tbl_extend('force', large_result, { text = string.rep('é', 600000) .. '\n' .. tostring(index) })
  assert(transfer({ replacement }, 'changes') == 'applied')
  vim.wait(10)
  local current_fold = view.projections[buffer].folds[1]
  assert(vim.api.nvim_win_call(first, function() return vim.fn.foldclosed(current_fold.first) end) == current_fold.first, 'Large-body replacement preserves closed folds after expression invalidation')
end
local published = store.conversations['stream-reader'].entities.live.text
assert(transfer({ { kind = 'append', id = 'live', expectedBytes = expected - 1, text = 'wrong' } }, 'changes') == 'gap')
assert(store.conversations['stream-reader'].entities.live.text == published, 'Append mismatch never concatenates')
store.begin_session('stream-reader', { subscriptionId = 'stream-reader', generation = tostring(generation) })
transfer({}, 'snapshot')
assert(store.conversations['stream-reader'].entities.live.text == published, 'Fresh hydration cannot erase unresolved partials')
transfer({ { kind = 'append', id = 'live', expectedBytes = expected, text = 'uncommitted' } }, 'changes', false)
subscriptions.disconnected()
assert(not store.conversations['stream-reader'].staging and store.conversations['stream-reader'].entities.live.text == published)
subscriptions.connected()
vim.wait(20)
local opens = #calls
local request = require('humanlayer.views').buffer('humanlayer://stream-test-request')
subscriptions.acquire_session('stream-reader', 'request:' .. request)
vim.api.nvim_win_set_buf(first, request)
vim.api.nvim_win_close(follower, true)
vim.wait(20)
assert(subscriptions.sessions['stream-reader'] and #calls == opens, 'Transcript-to-request replacement must not drop the shared follower')
vim.cmd('tabnew')
vim.wait(20)
assert(not subscriptions.sessions['stream-reader'], 'Inactive tabs retain no conversation follower')
assert(store.conversations['stream-reader'].entities.live.text == published, 'Hidden cache remains intact')
vim.cmd('tabclose')
vim.wait(20)
assert(subscriptions.sessions['stream-reader'], 'Returning to the tab refreshes the remote baseline')
vim.api.nvim_win_set_buf(first, vim.api.nvim_create_buf(true, false))
vim.wait(20)
assert(not subscriptions.sessions['stream-reader'], 'Hidden buffers retain zero followers')
view.apply = original
print(string.format('Phase 2 large folded fixture: 10000 tool lines, 10 commits, %d coalesced render, apply %.2f ms', burst_renders, burst_duration))
vim.api.nvim_buf_delete(buffer, { force = true })
vim.api.nvim_buf_delete(request, { force = true })
vim.api.nvim_buf_delete(draft, { force = true })
vim.cmd('tabclose')
vim.wait(20)
