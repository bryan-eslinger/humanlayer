local edit = require('humanlayer.queue_edit')
local a = { id = '00000000-0000-7000-8000-000000000001', content = 'Identical summary', baseline = 'a1' }
local b = { id = '00000000-0000-7000-8000-000000000002', content = a.content, baseline = 'b1' }
local remote = { a, b }
local copies = 0
local function id() copies = copies + 1; return 'copy-' .. copies end
local function prepare(model) return model:prepare('session', 'operation', id) end
local model = edit.restore(remote)
model:apply({ edit.row(b), edit.row(a), edit.row(a), edit.row(a) })
local input = assert(prepare(model))
assert(#input.changes == 3 and input.order.desiredIds[1] == b.id and copies == 2)
assert(vim.deep_equal(input, prepare(model)), 'Prepared copy IDs must remain stable')
model:apply({ edit.row(a), edit.row(b) })
assert(#assert(prepare(model)).changes == 0, 'Undo restores original intent')
model:apply({ edit.row(b) })
model:reconcile({ a, b, { id = 'append', content = 'unrelated', baseline = 'c1' } })
input = assert(prepare(model))
assert(input.changes[1].type == 'delete' and input.order == nil, 'Unrelated append cannot block an independent delete')
model:apply({ edit.row(b), edit.row(a) })
assert(not prepare(model), 'Reorder requires exact captured membership/order')
model:reconcile({ b })
assert(not prepare(model), 'Delivered dependencies conflict without deleting local text')
model:apply({ edit.row(a) .. 'corruption' }); assert(not prepare(model))
model:apply({ '/hl:broken/ Identical summary' }); assert(not prepare(model))
model = edit.restore(remote)
model:apply({ edit.row(b), edit.row(a), edit.row(a) })
local staged = vim.deepcopy(model.rows)
local edited = { id = a.id, content = 'Accepted full text\nwith details', baseline = 'a2' }
model:acknowledge(edited); model:reconcile({ edited, b })
assert(vim.deep_equal(model.rows, staged))
input = assert(prepare(model))
assert(input.changes[1].content == edited.content, 'Independent accepted text advances copy baseline')
edited = { id = a.id, content = 'Second accepted edit', baseline = 'a3' }
model:acknowledge(edited); model:reconcile({ edited, b })
assert(prepare(model), 'Repeated message writes preserve staged list rows')
local saved = model:snapshot(); saved.outcome = 'pending'; saved.submitted = input
local restored = edit.restore({}, saved)
assert(restored.outcome == 'unknown' and not prepare(restored))
assert(vim.deep_equal(restored.submitted, input))
print('Pure queue intent and recovery checks passed')
model = edit.restore(remote)
model:apply({ edit.row(a), edit.row(a), edit.row(b) })
input = assert(model:prepare('session', 'forced-copy', id, 2))
assert(input.delivery.type == 'interrupt' and input.delivery.selectedId == input.changes[1].id and input.delivery.expected == nil)
local selected_id = input.delivery.selectedId
assert(model:prepare('session', 'forced-copy', id, 2).delivery.selectedId == selected_id)
model = edit.restore(remote)
input = assert(model:prepare('session', 'forced-original', id, 2))
assert(input.delivery.selectedId == b.id and input.delivery.expected == b.baseline)
model:reconcile({ a })
assert(not model:prepare('session', 'missing-selection', id, 2), 'Missing selections cannot dispatch')
