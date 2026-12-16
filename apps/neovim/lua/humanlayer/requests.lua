local M = { outcomes = {}, buffers = {}, feedback = {}, previews = {} }
local function key(request) return request.id .. ':' .. request.revision end
local function valid(request)
  local store = require('humanlayer.store')
  local current = store.entities['request:' .. request.id]
  return not store.stale and current and current.revision == request.revision and (not request.context or vim.deep_equal(request.context, store.context))
end
local function retain(buffer, request)
  local interest = 'request:' .. buffer
  require('humanlayer.subscriptions').acquire(interest)
  require('humanlayer.subscriptions').acquire_session(request.sessionId, interest)
  vim.api.nvim_create_autocmd('BufWipeout', { buffer = buffer, once = true, callback = function()
    require('humanlayer.subscriptions').release_session(request.sessionId, interest)
    require('humanlayer.subscriptions').release(interest)
  end })
end
function M.send(request, response, callback)
  if not valid(request) then
    vim.notify('This request changed or is offline. Open it again before responding.', vim.log.levels.WARN)
    return
  end
  local id = key(request)
  if M.outcomes[id] then
    vim.notify('This response is pending, resolved, or unconfirmed. Check the conversation before responding again.', vim.log.levels.WARN)
    return
  end
  M.outcomes[id] = 'pending'
  local input = vim.tbl_extend('force', response, { requestId = request.id, revision = request.revision })
  require('humanlayer.bridge').request('request.respond', input, function(err, result)
    local outcome = err and (err.code == -32004 and 'stale' or err.code == -32602 and 'rejected' or 'unknown') or (result and result.outcome or 'unknown')
    M.outcomes[id] = (outcome ~= 'rejected' and outcome ~= 'stale') and outcome or nil
    local messages = {
      resolved = 'Response sent', rejected = 'Could not send your response. Your text remains available. Open the request and retry.',
      stale = 'This request changed or is no longer pending. Your text remains available.',
      unknown = 'Could not confirm your response was sent. Your text remains available. Check the conversation or another client before responding again.',
      pending = 'Your response is still pending. Check the conversation before responding again.',
    }
    vim.notify(messages[outcome] or messages.unknown, outcome == 'resolved' and vim.log.levels.INFO or vim.log.levels.WARN)
    if callback then callback(outcome) end
  end)
end
local function confirm(request, response, callback)
  local preview = require('humanlayer.views').buffer('humanlayer://response-preview/' .. vim.uv.hrtime())
  local lines = { request.name, 'Response: ' .. response.action, '' }
  if response.answers then
    for index, answer in ipairs(response.answers) do
      table.insert(lines, request.questions[index].question)
      table.insert(lines, table.concat(answer.selections, ', '))
      table.insert(lines, answer.text)
      table.insert(lines, '')
    end
  elseif response.feedback then
    for _, line in ipairs(vim.split(response.feedback, '\n', { plain = true })) do table.insert(lines, line) end
  end
  local display = {}
  for _, text in ipairs(lines) do
    for _, line in ipairs(vim.split(text:gsub('\r', ''):gsub('[%z\1-\8\11\12\14-\31\127]', '?'), '\n', { plain = true })) do table.insert(display, line) end
  end
  require('humanlayer.views').write(preview, display)
  M.previews[key(request)] = { buffer = preview, response = vim.deepcopy(response) }
  retain(preview, request)
  require('humanlayer.views').content(preview)
  vim.ui.select({ 'Send response', 'Cancel' }, { prompt = 'Send this response to the agent?' }, function(choice)
    if choice == 'Send response' then M.send(request, response, callback) end
  end)
end
function M.edit(request, action)
  local id = key(request) .. ':' .. action
  local buffer = M.feedback[id]
  if not buffer or not vim.api.nvim_buf_is_valid(buffer) then
    buffer = require('humanlayer.views').buffer('humanlayer://response/' .. request.id .. '/' .. request.revision .. '/' .. action)
    M.feedback[id] = buffer
    retain(buffer, request)
    vim.bo[buffer].modifiable = true
    vim.bo[buffer].filetype = 'markdown'
    vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerRespond', function()
      local text = table.concat(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), '\n')
      if not text:find('%S') then vim.notify('Enter feedback before sending', vim.log.levels.WARN); return end
      confirm(request, { action = action, feedback = text })
    end, {})
  end
  require('humanlayer.views').content(buffer)
  vim.notify('Enter your response, then run :HumanLayerRespond. Closing this buffer does not send it.', vim.log.levels.INFO)
end
function M.answer(request)
  if #request.questions == 0 then M.edit(request, 'answer'); return end
  local answers = {}
  local function question(index)
    local q = request.questions[index]
    if not q then confirm(request, { action = 'answer', answers = answers }); return end
    local selected = {}
    local function choose()
      local options = {}
      for _, option in ipairs(q.options) do
        table.insert(options, { label = (selected[option.label] and '[x] ' or '[ ] ') .. option.label .. (option.description ~= '' and ' - ' .. option.description or ''), value = option.label })
      end
      table.insert(options, { label = 'Write your own answer', own = true })
      if next(selected) then table.insert(options, { label = 'Use selected answers', done = true }) end
      vim.ui.select(options, { prompt = q.question, format_item = function(option) return option.label end }, function(option)
        if not option then return end
        local function finish(text)
          local selections = {}
          for _, item in ipairs(q.options) do if selected[item.label] then table.insert(selections, item.label) end end
          answers[index] = { selections = selections, text = text or '' }
          question(index + 1)
        end
        if option.own then
          vim.ui.input({ prompt = 'Your answer: ' }, function(text) if text and text:find('%S') then finish(text) end end)
        elseif option.done then finish('')
        elseif q.multiSelect then selected[option.value] = not selected[option.value] or nil; choose()
        else selected[option.value] = true; finish('') end
      end)
    end
    choose()
  end
  question(1)
end
function M.respond(request)
  if request.requestKind == 'question' then M.answer(request); return end
  local approve = request.requestKind == 'plan' and 'Build this plan' or 'Approve once'
  local deny = request.requestKind == 'plan' and 'Keep planning with feedback' or 'Deny with feedback'
  vim.ui.select({ approve, deny, 'Cancel' }, { prompt = request.name }, function(choice)
    if choice == approve then confirm(request, { action = 'approve' })
    elseif choice == deny then M.edit(request, 'deny') end
  end)
end
function M.inspect(request)
  if not valid(request) then vim.notify('Reconnect before opening this request', vim.log.levels.WARN); return end
  require('humanlayer.bridge').request('request.inspect', { requestId = request.id, revision = request.revision }, function(err, detail)
    if err or not detail or not valid(request) then
      vim.notify('Could not open the request. Refresh the conversation and retry.', vim.log.levels.WARN)
      return
    end
    local id = key(request)
    detail.context = vim.deepcopy(require('humanlayer.store').context)
    local buffer = M.buffers[id]
    if not buffer or not vim.api.nvim_buf_is_valid(buffer) then
      buffer = require('humanlayer.views').buffer('humanlayer://request/' .. request.id .. '/' .. request.revision)
      M.buffers[id] = buffer
      retain(buffer, request)
      vim.keymap.set('n', 'r', function() M.respond(detail) end, { buffer = buffer, desc = 'Respond to request' })
      vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerRespond', function() M.respond(detail) end, {})
    end
    local lines = { detail.name, 'r: respond | :HumanLayerRespond', 'Only this request is approved. No standing permissions are changed.', '' }
    for _, line in ipairs(vim.split(detail.details:gsub('\r', ''):gsub('[%z\1-\8\11\12\14-\31\127]', '?'), '\n', { plain = true })) do table.insert(lines, line) end
    require('humanlayer.views').write(buffer, lines)
    require('humanlayer.views').content(buffer)
  end)
end
function M.choose(id)
  local requests = {}
  for _, request in ipairs(require('humanlayer.store').attention(id)) do if request.kind == 'request' then table.insert(requests, request) end end
  if #requests == 0 then vim.notify('No pending requests. Inspect the conversation for other activity.', vim.log.levels.INFO); return end
  vim.ui.select(requests, { prompt = 'Inspect a request', format_item = function(request) return request.name end }, function(request)
    if request then M.inspect(request) end
  end)
end
return M
