local M = {}
local methods = {}
local function copy(value)
  if type(value) ~= 'table' then return value end
  local result = {}; for key, item in pairs(value) do result[key] = copy(item) end; return result
end
local function equal(a, b)
  if type(a) ~= type(b) then return false end
  if type(a) ~= 'table' then return a == b end
  for key, value in pairs(a) do if not equal(value, b[key]) then return false end end
  for key in pairs(b) do if a[key] == nil then return false end end
  return true
end
local function summary(text) return text:gsub('[%c]', ' '):sub(1, 120) end
function M.row(message) return '/hl:' .. message.id .. '/ ' .. summary(message.content) end
function M.rows(messages)
  local rows = {}; for _, message in ipairs(messages) do rows[#rows + 1] = M.row(message) end; return rows
end
function M.identity(row) return row:match('^/hl:([%da-f%-]+)/ ') end
function M.validate(saved)
  assert(type(saved) == 'table' and type(saved.baseline) == 'table' and type(saved.rows) == 'table')
  for _, message in ipairs(saved.baseline) do
    assert(type(message.id) == 'string' and type(message.content) == 'string' and type(message.baseline) == 'string')
  end
  for _, row in ipairs(saved.rows) do assert(type(row) == 'string') end
  assert(saved.outcome == nil or ({ pending = true, unknown = true, rejected = true, accepted = true })[saved.outcome])
  if saved.submitted then
    local submission = saved.submitted
    assert(type(submission) == 'table' and type(submission.operationId) == 'string' and type(submission.sessionId) == 'string')
    assert(type(submission.changes) == 'table' and (submission.delivery.type == 'normal' or (submission.delivery.type == 'interrupt' and type(submission.delivery.selectedId) == 'string')))
    for _, change in ipairs(submission.changes) do
      assert(type(change.id) == 'string' and ({ create = true, update = true, delete = true })[change.type])
      if change.type ~= 'create' then assert(type(change.expected) == 'string') end
      if change.type ~= 'delete' then assert(type(change.content) == 'string') end
    end
  end
  assert(saved.text == nil or type(saved.text) == 'string')
  assert(saved.messageId == nil or type(saved.messageId) == 'string')
end
function M.restore(remote, saved)
  if saved then M.validate(saved) end
  local state = copy(saved or { baseline = remote, rows = M.rows(remote) })
  if state.outcome == 'pending' then state.outcome = 'unknown' end
  state.remote, state.copies = copy(remote), state.copies or {}
  return setmetatable(state, { __index = methods })
end
function methods:snapshot()
  return copy({ baseline = self.baseline, rows = self.rows, copies = self.copies, outcome = self.outcome,
    submitted = self.submitted, submittedRows = self.submittedRows, text = self.text, messageId = self.messageId, acceptedRows = self.acceptedRows, editors = self.editors, deliveryResult = self.deliveryResult })
end
function methods:apply(rows) self.rows = #rows == 1 and rows[1] == '' and {} or copy(rows) end
function methods:modified() return not equal(self.rows, M.rows(self.baseline)) end
function methods:reconcile(remote)
  if not self:modified() and self.outcome ~= 'pending' and self.outcome ~= 'unknown' then
    self.baseline, self.rows = copy(remote), M.rows(remote)
  end
  self.remote = copy(remote)
end
function methods:acknowledge(message)
  local modified = self:modified()
  for index, prior in ipairs(self.remote) do if prior.id == message.id then self.remote[index] = copy(message) end end
  for index, prior in ipairs(self.baseline) do
    if prior.id == message.id then
      -- Advance an acknowledged editor write without changing staged row intent or undo history.
      self.acceptedRows = self.acceptedRows or {}; self.acceptedRows[M.row(prior)] = true
      self.baseline[index] = copy(message)
    end
  end
  if not modified then self.rows = M.rows(self.baseline) end
end
function methods:prepare(session, operation, new_id, selected_row)
  if self.outcome == 'pending' or self.outcome == 'unknown' then return nil, 'Check the saved operation outcome before writing again.' end
  local baseline, live, occurrences, changes, desired, expected, surviving = {}, {}, {}, {}, {}, {}, {}
  for _, message in ipairs(self.baseline) do baseline[message.id] = message; expected[#expected + 1] = message.id end
  for _, message in ipairs(self.remote) do live[message.id] = message end
  for _, row in ipairs(self.rows) do
    if row ~= '' then
      local id = M.identity(row)
      local message = id and baseline[id]
      if not message or (row ~= M.row(message) and not (self.acceptedRows or {})[row]) then return nil, 'Could not read a queue row. Undo the summary or identity edit; use Enter to edit full text.' end
      local occurrence = (occurrences[id] or 0) + 1; occurrences[id] = occurrence
      surviving[id] = true
      if occurrence == 1 then desired[#desired + 1] = id
      else
        if not live[id] or live[id].baseline ~= message.baseline then return nil, 'A copied message changed or left the queue. Compare your changes before writing.' end
        local key = id .. ':' .. occurrence
        self.copies[key] = self.copies[key] or new_id()
        desired[#desired + 1] = self.copies[key]
        changes[#changes + 1] = { type = 'create', id = self.copies[key], content = message.content }
      end
    end
  end
  for _, message in ipairs(self.baseline) do
    if not surviving[message.id] or (occurrences[message.id] or 0) > 1 then
      if not live[message.id] or live[message.id].baseline ~= message.baseline then return nil, 'A changed message left the queue or was edited elsewhere. Compare your changes before writing.' end
      changes[#changes + 1] = not surviving[message.id]
        and { type = 'delete', id = message.id, expected = message.baseline }
        or { type = 'update', id = message.id, expected = message.baseline, content = message.content }
    end
  end
  local original_survivors = {}; for _, id in ipairs(expected) do if surviving[id] then original_survivors[#original_survivors + 1] = id end end
  local order
  if not equal(desired, original_survivors) then
    local live_ids = {}; for _, message in ipairs(self.remote) do live_ids[#live_ids + 1] = message.id end
    if not equal(expected, live_ids) then return nil, 'The queue order changed. Compare the live queue before writing.' end
    order = { expectedIds = expected, desiredIds = desired }
  end
  local delivery = { type = 'normal' }
  if selected_row then
    local selected = desired[selected_row]
    if not selected then return nil, 'Select a pending message before writing. Your changes are preserved.' end
    local source = M.identity(self.rows[selected_row])
    if not live[source] or live[source].baseline ~= baseline[source].baseline then return nil, 'The selected message changed or left the queue. Compare your changes before writing.' end
    delivery = { type = 'interrupt', selectedId = selected, expected = selected == source and baseline[source].baseline or nil }
  end
  return { sessionId = session, operationId = operation, changes = changes, order = order, delivery = delivery }
end
function methods:accept(remote)
  self.outcome = 'accepted'
  if equal(self.rows, self.submittedRows) then self.baseline, self.rows, self.copies = copy(remote), M.rows(remote), {} end
  self.remote = copy(remote)
end
return M
