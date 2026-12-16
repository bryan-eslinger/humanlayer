local store = require('humanlayer.store')
local requests = require('humanlayer.requests')
local view = require('humanlayer.request_view')
local fixture = vim.json.decode(table.concat(vim.fn.readfile(vim.env.HUMANLAYER_TEST_REQUEST), '\n'))
local calls, pending, inspected = {}, nil, nil
package.loaded['humanlayer.bridge'] = {
  ensure = function() end,
  request = function(method, params, callback)
    if method == 'request.inspect' then callback(nil, vim.deepcopy(inspected))
    elseif method == 'request.respond' then calls[#calls + 1] = params; pending = callback
    else callback(nil, { subscriptionId = method, generation = method }) end
  end,
}
store.identity({ accountId = 'phase4-user', organizationId = 'test-org', environment = 'local', apiOrigin = 'http://localhost:8700', syncOrigin = 'http://localhost:8888' })
store.state, store.stale = 'ready', false
local function keys(value)
  vim.v.errmsg = ''
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(value, true, false, true), 'xt', false)
  assert(vim.v.errmsg == '', value .. ': ' .. vim.v.errmsg)
end
local function open(kind, suffix, questions)
  inspected = vim.deepcopy(fixture)
  inspected.id, inspected.requestKind = 'phase4-' .. suffix, kind
  inspected.questions = questions or (kind == 'question' and fixture.questions or {})
  store.entities['request:' .. inspected.id] = vim.tbl_extend('force', inspected, { kind = 'request' })
  local before, focus = #vim.api.nvim_tabpage_list_wins(0), vim.api.nvim_get_current_win()
  store.changed()
  assert(#vim.api.nvim_tabpage_list_wins(0) == before and vim.api.nvim_get_current_win() == focus, 'Arrival cannot open or focus a request')
  requests.inspect(inspected)
  local entry
  for _, candidate in pairs(view.entries) do if candidate.response.request.id == inspected.id then entry = candidate end end
  assert(entry and not entry.response.decision)
  assert(#vim.api.nvim_tabpage_list_wins(0) <= before + 1, 'Explicit opening creates or reuses a request split')
  return entry
end
local function select(entry, option)
  for row, index in pairs(entry.rows) do if index == option then vim.api.nvim_win_set_cursor(0, { row, 0 }); keys('<Space>'); return end end
  error('Missing choice')
end
local function write(command, expected)
  local count = #calls
  vim.cmd(command)
  assert(#calls == count + (expected and 1 or 0), command .. ' dispatch count')
end
local multi = vim.deepcopy(fixture.questions[1])
local single = vim.deepcopy(multi); single.multiSelect = false; single.question = 'Second question\nWith context'
local entry = open('question', 'questions', { multi, single })
keys('jjkk'); write('write!', false)
select(entry, 1); select(entry, 2)
assert(#entry.response.answers[1].selections == 2 and #calls == 0)
select(entry, #entry.response:choices())
local text, window, count = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win(), #vim.api.nvim_tabpage_list_wins(0)
local marks = vim.api.nvim_buf_get_extmarks(text, vim.api.nvim_create_namespace('humanlayer-request-context'), 0, -1, { details = true })
assert(#marks == 1 and marks[1][4].virt_lines[1][1][1]:find(multi.question, 1, true), 'Question context is read-only decoration, not answer text')
keys('iWritten q answer<CR>  second line<Esc>')
assert(vim.api.nvim_get_current_buf() == text and vim.fn.mode() == 'n')
marks = vim.api.nvim_buf_get_extmarks(text, vim.api.nvim_create_namespace('humanlayer-request-context'), 0, -1, { details = true })
assert(marks[1][2] == 0 and marks[1][3] == 0, 'Context stays above the first answer line while editing')
assert(vim.api.nvim_get_current_win() == window and #vim.api.nvim_tabpage_list_wins(0) == count)
keys('q')
assert(vim.api.nvim_get_current_buf() == entry.choices and entry.response.answers[1].active == 'text', 'q changes presentation, not active answer')
assert(#entry.response.answers[1].selections == 2)
keys(']m'); assert(entry.response.current == 2)
keys('[m'); assert(entry.response.current == 1)
write('write', false)
assert(entry.response.current == 2, 'Incomplete write moves to first unanswered question')
select(entry, 1); select(entry, 2)
assert(vim.deep_equal(entry.response.answers[2].selections, { 'Integration' }))
write('write!', true)
assert(calls[#calls].requestId == entry.response.request.id)
assert(vim.deep_equal(calls[#calls].answers, { { selections = {}, text = 'Written q answer\n  second line' }, { selections = { 'Integration' }, text = '' } }))
write('write', false)
pending(nil, { outcome = 'rejected' })
assert(entry.response.outcome == 'rejected')
keys('[m'); select(entry, 1)
assert(entry.response.answers[1].text:find('Written q answer') and entry.response.answers[1].active == 'choices')
write('write', true)
assert(calls[#calls].answers[1].text == '')
pending(nil, { outcome = 'resolved' })
assert(vim.api.nvim_get_current_buf() == require('humanlayer.conversation').buffers[fixture.sessionId], 'Acceptance returns to conversation, not another request')
assert(#vim.api.nvim_tabpage_list_wins(0) <= count, 'Acceptance does not open the next request')
local tool = open('tool', 'tool')
write('write', false); write('write!', false)
select(tool, 1); assert(#calls == 2)
write('write', true); assert(calls[#calls].action == 'approve' and calls[#calls].feedback == nil)
pending(nil, { outcome = 'resolved' })
local deny = open('tool', 'deny')
select(deny, 2); write('write!', true)
assert(calls[#calls].action == 'deny' and calls[#calls].feedback == nil)
pending(nil, { outcome = 'resolved' })
local feedback = open('tool', 'feedback')
select(feedback, 3)
local answer_buffer = vim.api.nvim_get_current_buf()
keys('iDo not run<CR>  exact feedback q<Esc>')
assert(vim.api.nvim_get_current_buf() == answer_buffer)
keys('q'); assert(feedback.response.decision == 'feedback')
write('write', true)
assert(calls[#calls].feedback == 'Do not run\n  exact feedback q')
pending({ code = -32000 })
assert(feedback.response.outcome == 'unknown')
write('write!', false)
local records = require('humanlayer.drafts').list(store.context, 'request:' .. fixture.sessionId)
local saved
for _, record in ipairs(records) do if record.request.inspected.id == feedback.response.request.id then saved = record end end
assert(saved and saved.request.submitted.feedback == calls[#calls].feedback)
local restored = require('humanlayer.request_response').restore(saved.request.inspected, saved.request)
assert(restored.outcome == 'unknown' and not restored:prepare(), 'Unknown restore never replays')
local plan = open('plan', 'plan')
select(plan, 2); keys('iAdd tests<Esc>'); write('write!', true)
assert(calls[#calls].action == 'deny' and calls[#calls].feedback == 'Add tests')
pending(nil, { outcome = 'rejected' })
keys('q'); select(plan, 1); write('write', true)
assert(calls[#calls].action == 'approve' and calls[#calls].feedback == nil)
pending(nil, { outcome = 'resolved' })
local stale = open('tool', 'stale')
select(stale, 1)
store.entities['request:' .. stale.response.request.id].revision = 'changed'
write('write!', false)
store.entities['request:' .. stale.response.request.id] = nil
write('write', false)
store.entities['request:' .. stale.response.request.id] = vim.deepcopy(stale.response.request)
local original = vim.deepcopy(store.context)
store.identity({ accountId = 'other-phase4-user' }); store.stale = false
write('write', false)
store.identity(original); store.state, store.stale = 'ready', false
local fallback = open('question', 'fallback', {})
select(fallback, 1); keys('iFallback answer<Esc>'); write('write', true)
assert(calls[#calls].feedback == 'Fallback answer')
pending(nil, { outcome = 'resolved' })
local ordinary = vim.api.nvim_create_buf(true, false)
vim.api.nvim_set_current_buf(ordinary)
vim.api.nvim_buf_set_lines(ordinary, 0, -1, false, { 'ordinary file' })
local path = vim.fn.tempname()
vim.cmd('write ' .. path)
assert(vim.fn.readfile(path)[1] == 'ordinary file'); vim.fn.delete(path)
assert(#calls == 8, 'Only explicit complete responses dispatch')
local late = open('question', 'late')
select(late, 3); keys('iSubmitted answer<Esc>')
local late_buffer = vim.api.nvim_get_current_buf()
local save = require('humanlayer.drafts').save
require('humanlayer.drafts').save = function() return nil end
write('write', false)
assert(late.response.outcome == nil and late.response.answers[1].text == 'Submitted answer')
require('humanlayer.drafts').save = save
write('write', true)
vim.api.nvim_buf_set_lines(late_buffer, 0, -1, false, { 'Newer answer retained' })
pending(nil, { outcome = 'resolved' })
assert(late.response.answers[1].text == 'Newer answer retained' and late.response.submitted.answers[1].text == 'Submitted answer')
local hidden = open('question', 'hidden')
select(hidden, 1); select(hidden, 3); keys('iHidden unsent text<Esc>q')
vim.cmd('close')
requests.inspect(inspected)
assert(vim.api.nvim_get_current_buf() == hidden.choices and hidden.response.answers[1].text == 'Hidden unsent text')
select(hidden, 3)
vim.api.nvim_buf_delete(hidden.choices, { force = true })
keys('q')
assert(vim.api.nvim_buf_is_valid(hidden.choices), 'Wiping inactive choice buffer does not strand written answers')
select(hidden, 2); write('write!', true)
pending({ code = -32004 })
assert(hidden.response.outcome == 'stale' and hidden.response.answers[1].text == 'Hidden unsent text')
write('write', false)
local record = require('humanlayer.drafts').list(store.context, 'request:' .. fixture.sessionId)[1]
local invalid = vim.deepcopy(record.request)
invalid.inspected.token = 'not-allowed'
assert(not pcall(require('humanlayer.request_response').validate, invalid), 'Credential metadata is not a supported response field')
invalid = vim.deepcopy(record.request); invalid.answers[1].active = 'unsupported'
assert(not pcall(require('humanlayer.request_response').validate, invalid))
local concurrent = open('question', 'concurrent')
select(concurrent, 3); keys('iShared response<Esc>q')
local shared
for _, candidate in ipairs(require('humanlayer.drafts').list(store.context, 'request:' .. fixture.sessionId)) do
  if candidate.request.inspected.id == concurrent.response.request.id then shared = candidate end
end
local branch = require('humanlayer.drafts').new(store.context, 'request:' .. fixture.sessionId, vim.deepcopy(shared))
branch.request.answers[1].text, branch.text = 'Other editor response', 'Other editor response'
assert(require('humanlayer.drafts').save(branch))
select(concurrent, 3); keys('A from this editor<Esc>q')
local select_ui = vim.ui.select
vim.ui.select = function(items, _, callback)
  for _, candidate in ipairs(items) do if candidate.id == branch.parent then callback(candidate); return end end
  error('Missing concurrent response branch')
end
requests.inspect(inspected)
vim.ui.select = select_ui
local other
for _, candidate in pairs(view.entries) do if candidate.response.answers[1].text == 'Other editor response' then other = candidate end end
assert(other and other ~= concurrent, 'Explicitly recovering a concurrent branch never substitutes the already-open response')
assert(concurrent.response.answers[1].text == 'Shared response from this editor')
assert(#calls == 10, 'Concurrent response recovery never dispatches')
