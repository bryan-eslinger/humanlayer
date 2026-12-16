local M = {}
local Response = {}
Response.__index = Response
local function copy(value)
  if type(value) ~= 'table' then return value end
  local result = {}
  for key, item in pairs(value) do result[key] = copy(item) end
  return result
end
function M.restore(request, saved)
  local self = setmetatable({ request = copy(request), current = 1, answers = {}, presentation = 'choices' }, Response)
  for index = 1, math.max(1, #request.questions) do self.answers[index] = { selections = {}, text = '' } end
  if saved then
    assert(saved.inspected.id == request.id and saved.inspected.revision == request.revision)
    self.current, self.answers, self.decision = saved.current, copy(saved.answers), saved.decision
    self.presentation, self.outcome, self.submitted = saved.presentation, saved.outcome, copy(saved.submitted)
    if self.outcome == 'pending' then self.outcome = 'unknown' end
  end
  return self
end
function Response:snapshot()
  return copy({ inspected = self.request, current = self.current, answers = self.answers, decision = self.decision,
    presentation = self.presentation, outcome = self.outcome, submitted = self.submitted })
end
function Response:choices()
  if self.request.requestKind == 'question' then
    local options = {}
    local question = self.request.questions[self.current]
    for _, option in ipairs(question and question.options or {}) do
      options[#options + 1] = { id = option.label, label = option.label, description = option.description }
    end
    options[#options + 1] = { id = '__write', label = 'Write an answer', writing = true }
    return options
  end
  if self.request.requestKind == 'plan' then
    return { { id = 'approve', label = 'Build' }, { id = 'deny', label = 'Keep planning', writing = true } }
  end
  return { { id = 'approve', label = 'Approve once' }, { id = 'deny', label = 'Deny' },
    { id = 'feedback', label = 'Deny with feedback', writing = true } }
end
function Response:select(index)
  local option = self:choices()[index]
  if not option then return end
  local answer = self.answers[self.current]
  if self.request.requestKind == 'question' then
    if option.writing then answer.active = 'text'
    else
      local question = self.request.questions[self.current]
      if not question.multiSelect then answer.selections = { option.id }
      else
        local found
        for i, label in ipairs(answer.selections) do if label == option.id then table.remove(answer.selections, i); found = true; break end end
        if not found then answer.selections[#answer.selections + 1] = option.id end
      end
      answer.active = 'choices'
    end
  else self.decision = option.id end
  if option.writing then self.presentation = 'text' end
end
function Response:set_text(text, index)
  local answer = self.answers[index or self.current]
  answer.text = text
  if self.request.requestKind == 'question' then answer.active = 'text' end
end
function Response:navigate(delta)
  self.current = math.max(1, math.min(math.max(1, #self.request.questions), self.current + delta))
end
function Response:prepare()
  if self.outcome == 'pending' or self.outcome == 'unknown' or self.outcome == 'resolved' or self.outcome == 'stale' then
    return nil, 'Check the conversation before responding. Your saved response remains available.'
  end
  if self.request.requestKind ~= 'question' then
    if not self.decision then return nil, 'Select a decision before writing.' end
    local feedback = self.answers[1].text
    if self.decision == 'feedback' and not feedback:find('%S') then return nil, 'Enter feedback before writing.' end
    return { action = self.decision == 'approve' and 'approve' or 'deny',
      feedback = (self.decision == 'feedback' or self.decision == 'deny' and self.request.requestKind == 'plan') and feedback or nil }
  end
  local answers = {}
  for index, answer in ipairs(self.answers) do
    local written = answer.active == 'text'
    if (written and not answer.text:find('%S')) or (not written and #answer.selections == 0) then
      self.current = index
      return nil, 'Answer this question before writing the complete response.'
    end
    answers[index] = { selections = written and {} or copy(answer.selections), text = written and answer.text or '' }
  end
  if #self.request.questions == 0 then return { action = 'answer', feedback = answers[1].text } end
  return { action = 'answer', answers = answers }
end
function Response:accept_outcome(outcome) self.outcome = outcome end
local function fields(value, allowed)
  assert(type(value) == 'table', 'Invalid saved response')
  for key, item in pairs(value) do assert(allowed[key] == type(item), 'Invalid saved response field') end
end
local function array(value, check)
  assert(type(value) == 'table')
  for key, item in pairs(value) do assert(type(key) == 'number' and key >= 1 and key <= #value and key % 1 == 0); check(item) end
end
function M.validate(saved)
  fields(saved, { inspected = 'table', current = 'number', answers = 'table', decision = 'string', presentation = 'string', outcome = 'string', submitted = 'table' })
  local request = saved.inspected
  fields(request, { id = 'string', sessionId = 'string', taskId = 'string', revision = 'string', requestKind = 'string', name = 'string', details = 'string', questions = 'table' })
  for _, key in ipairs({ 'id', 'sessionId', 'taskId', 'revision', 'name', 'details' }) do assert(type(request[key]) == 'string') end
  assert(request.requestKind == 'question' or request.requestKind == 'tool' or request.requestKind == 'plan')
  array(request.questions, function(question)
    fields(question, { question = 'string', multiSelect = 'boolean', options = 'table' })
    assert(type(question.question) == 'string' and type(question.multiSelect) == 'boolean')
    array(question.options, function(option)
      fields(option, { label = 'string', description = 'string' })
      assert(type(option.label) == 'string' and type(option.description) == 'string')
    end)
  end)
  assert(saved.current >= 1 and saved.current <= math.max(1, #request.questions) and saved.current % 1 == 0)
  assert(saved.presentation == 'choices' or saved.presentation == 'text')
  assert(saved.decision == nil or saved.decision == 'approve' or saved.decision == 'deny' or saved.decision == 'feedback')
  assert(saved.outcome == nil or ({ pending = true, unknown = true, rejected = true, stale = true, resolved = true })[saved.outcome])
  assert(#saved.answers == math.max(1, #request.questions))
  local function answer(value)
    fields(value, { selections = 'table', text = 'string', active = 'string' })
    assert(type(value.text) == 'string' and (value.active == nil or value.active == 'text' or value.active == 'choices'))
    array(value.selections, function(label) assert(type(label) == 'string') end)
  end
  array(saved.answers, answer)
  for index, value in ipairs(saved.answers) do
    local seen = {}
    local question = request.questions[index]
    for _, label in ipairs(value.selections) do
      local found = false
      for _, option in ipairs(question and question.options or {}) do if option.label == label then found = true end end
      assert(found and not seen[label]); seen[label] = true
    end
    assert(not question or question.multiSelect or #value.selections <= 1)
  end
  if saved.submitted then
    fields(saved.submitted, { action = 'string', feedback = 'string', answers = 'table' })
    assert(saved.submitted.action == 'approve' or saved.submitted.action == 'deny' or saved.submitted.action == 'answer')
    if saved.submitted.answers then array(saved.submitted.answers, answer) end
  end
  return saved
end
return M
