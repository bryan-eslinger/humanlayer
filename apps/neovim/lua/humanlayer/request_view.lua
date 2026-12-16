local M = { entries = {}, unsaved = {} }
local drafts = require('humanlayer.drafts')
local paths = require('humanlayer.state_paths')
local namespace = vim.api.nvim_create_namespace('humanlayer-request-context')
local function key(context, request) return paths.scope(context) .. ':' .. request.id .. ':' .. request.revision end
local function clean(text) return text:gsub('\r', ''):gsub('[%z\1-\8\11\12\14-\31\127]', '?') end
local function lines(text) return vim.split(clean(text), '\n', { plain = true }) end
local function map(buffer, name, callback, description)
  local mapping = require('humanlayer.config').values.requestMappings[name]
  if mapping and mapping ~= '' then vim.keymap.set('n', mapping, callback, { buffer = buffer, desc = description }) end
end
local function valid(entry)
  local store = require('humanlayer.store')
  local current = store.entities['request:' .. entry.response.request.id]
  return not store.stale and current and current.revision == entry.response.request.revision and vim.deep_equal(entry.draft.context, store.context)
end
function M.persist(entry)
  local text = {}
  for index, buffer in pairs(entry.texts) do
    if vim.api.nvim_buf_is_valid(buffer) then entry.response.answers[index].text = table.concat(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), '\n') end
  end
  entry.draft.request = entry.response:snapshot()
  for _, answer in ipairs(entry.response.answers) do text[#text + 1] = answer.text end
  entry.draft.text = table.concat(text, '\n\n')
  return drafts.save(entry.draft)
end
local function status(entry)
  local response = entry.response
  local labels = { pending = 'Sending response', unknown = 'Response unconfirmed - check conversation', rejected = 'Not sent - response retained', stale = 'Request expired - response retained', resolved = 'Response sent' }
  local label = not valid(entry) and 'Request changed or offline - response retained' or labels[response.outcome] or 'Response autosaves locally'
  for buffer in pairs(entry.buffers) do
    for _, window in ipairs(vim.fn.win_findbuf(buffer)) do
      if entry.winbars[window] == nil then entry.winbars[window] = vim.wo[window].winbar end
      vim.wo[window].winbar = clean(response.request.name):gsub('%%', '%%%%') .. ' | :w and :w! respond | ' .. label
    end
  end
end
function M.write(entry)
  entry.window = vim.api.nvim_get_current_win()
  M.persist(entry)
  if not valid(entry) then
    vim.notify('Could not send the response. This request changed or is offline. Your response is retained; check the conversation.', vim.log.levels.WARN)
    status(entry); return
  end
  local response, message = entry.response:prepare()
  if not response then M.render(entry); vim.notify(message, vim.log.levels.WARN); return end
  local previous = entry.response.outcome
  entry.response.submitted, entry.response.outcome = vim.deepcopy(response), 'pending'
  if not M.persist(entry) then entry.response.submitted, entry.response.outcome = nil, previous; return end
  status(entry)
  local request = entry.response.request
  require('humanlayer.bridge').request('request.respond', vim.tbl_extend('force', response, { requestId = request.id, revision = request.revision }), function(err, result)
    local outcome = err and (err.code == -32004 and 'stale' or err.code == -32602 and 'rejected' or 'unknown') or result and result.outcome or 'unknown'
    if not ({ resolved = true, rejected = true, stale = true, unknown = true, pending = true })[outcome] then outcome = 'unknown' end
    -- Another pending result does not establish acceptance of this editor's response.
    entry.response:accept_outcome(outcome == 'pending' and 'unknown' or outcome)
    M.persist(entry); status(entry)
    if outcome == 'resolved' then
      vim.notify('Response sent')
      if entry.buffers[vim.api.nvim_get_current_buf()] and vim.deep_equal(entry.draft.context, require('humanlayer.store').context) then
        local transcript = require('humanlayer.conversation').open(request.sessionId, false)
        if transcript then
          local target
          for _, window in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            if vim.api.nvim_win_get_buf(window) == transcript then target = window; break end
          end
          if target then vim.api.nvim_win_close(0, true); vim.api.nvim_set_current_win(target)
          else vim.api.nvim_win_set_buf(0, transcript) end
        end
      end
    else
      vim.notify(outcome == 'rejected' and 'Could not send the response. Your response is saved; check access before retrying.'
        or outcome == 'stale' and 'Could not send the response. This request changed or was answered elsewhere. Your response is saved.'
        or 'Could not confirm the response was sent. Your response is saved; check the conversation before responding again.', vim.log.levels.WARN)
    end
  end)
end
local function setup(entry, buffer)
  entry.buffers[buffer] = true
  vim.b[buffer].humanlayer_request = true
  vim.bo[buffer].buftype, vim.bo[buffer].bufhidden = 'acwrite', 'hide'
  vim.bo[buffer].swapfile, vim.bo[buffer].undofile, vim.bo[buffer].modeline = false, false, false
  local subscriptions = require('humanlayer.subscriptions')
  subscriptions.acquire('request:' .. buffer)
  subscriptions.acquire_session(entry.response.request.sessionId, 'request:' .. buffer)
  vim.api.nvim_create_autocmd('BufWriteCmd', { buffer = buffer, callback = function() M.write(entry) end })
  vim.api.nvim_create_autocmd({ 'FileWriteCmd', 'FileAppendCmd' }, { buffer = buffer, callback = function() error('Use :write to respond; alternate destinations are disabled.') end })
  vim.api.nvim_create_autocmd({ 'BufLeave', 'TextChanged', 'TextChangedI' }, { buffer = buffer, callback = function() M.persist(entry) end })
  vim.api.nvim_create_autocmd('BufWinEnter', { buffer = buffer, callback = function() status(entry) end })
  vim.api.nvim_create_autocmd('BufWinLeave', { buffer = buffer, callback = function()
    local window = vim.api.nvim_get_current_win()
    if entry.winbars[window] ~= nil then vim.wo[window].winbar = entry.winbars[window]; entry.winbars[window] = nil end
  end })
  vim.api.nvim_create_autocmd('BufWipeout', { buffer = buffer, callback = function()
    if not M.persist(entry) then M.unsaved[entry.key] = entry.draft end
    subscriptions.release_session(entry.response.request.sessionId, 'request:' .. buffer)
    subscriptions.release('request:' .. buffer)
    entry.buffers[buffer] = nil
    if not next(entry.buffers) then M.entries[entry.key] = nil; entry.unwatch() end
  end })
  vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerRespond', function() M.write(entry) end, {})
  vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerRequestChoices', function() entry.window = vim.api.nvim_get_current_win(); M.persist(entry); entry.response.presentation = 'choices'; M.render(entry) end, {})
  vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerTranscript', function() require('humanlayer.conversation').open(entry.response.request.sessionId) end, {})
  for name, delta in pairs({ previous_question = -1, next_question = 1 }) do
    map(buffer, name, function() entry.window = vim.api.nvim_get_current_win(); M.persist(entry); entry.response:navigate(delta); M.render(entry) end, 'Navigate request questions')
  end
end
local function context(entry)
  local response = entry.response
  local question = response.request.questions[response.current]
  return question and ('Question ' .. response.current .. '/' .. #response.request.questions .. ': ' .. question.question) or response.request.details
end
local function text_buffer(entry)
  local index = entry.response.current
  local buffer = entry.texts[index]
  if buffer and vim.api.nvim_buf_is_valid(buffer) then return buffer end
  buffer = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(buffer, 'humanlayer://request-answer/' .. entry.viewId .. '/' .. index)
  entry.texts[index] = buffer
  vim.bo[buffer].filetype = 'markdown'
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, vim.split(entry.response.answers[index].text, '\n', { plain = true }))
  vim.bo[buffer].modified = false
  setup(entry, buffer)
  vim.api.nvim_buf_attach(buffer, false, { on_lines = function()
    entry.response:set_text(table.concat(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), '\n'), index)
    vim.schedule(function() if vim.api.nvim_buf_is_valid(buffer) then M.persist(entry) end end)
  end })
  map(buffer, 'choices', function() entry.window = vim.api.nvim_get_current_win(); M.persist(entry); entry.response.presentation = 'choices'; M.render(entry) end, 'Return to response choices (overrides macro recording)')
  return buffer
end
local function choices_buffer(entry)
  if entry.choices and vim.api.nvim_buf_is_valid(entry.choices) then return entry.choices end
  entry.choices = require('humanlayer.views').buffer('humanlayer://request/' .. entry.response.request.id .. '/' .. entry.viewId)
  setup(entry, entry.choices)
  map(entry.choices, 'select', function()
    entry.window = vim.api.nvim_get_current_win()
    entry.response:select(entry.rows[vim.api.nvim_win_get_cursor(0)[1]])
    M.render(entry)
  end, 'Select response without sending')
  return entry.choices
end
function M.render(entry)
  local response = entry.response
  local buffer
  if response.presentation == 'text' then
    buffer = text_buffer(entry)
    local virtual = {}
    for _, line in ipairs(lines(context(entry))) do virtual[#virtual + 1] = { { line, 'Comment' } } end
    virtual[#virtual + 1] = { { 'Write your response below | normal q: choices (not macro recording) | [m / ]m: questions', 'Comment' } }
    vim.api.nvim_buf_clear_namespace(buffer, namespace, 0, -1)
    vim.api.nvim_buf_set_extmark(buffer, namespace, 0, 0, { virt_lines = virtual, virt_lines_above = true, right_gravity = false })
  else
    buffer = choices_buffer(entry)
    local display = { response.request.name, 'j/k: move | Space: select | :w / :w!: respond | [m / ]m: questions', '' }
    for _, line in ipairs(lines(context(entry))) do display[#display + 1] = line end
    display[#display + 1] = ''
    entry.rows = {}
    local answer = response.answers[response.current]
    for index, option in ipairs(response:choices()) do
      local selected = response.request.requestKind == 'question' and (option.writing and answer.active == 'text' or not option.writing and answer.active == 'choices' and vim.tbl_contains(answer.selections, option.id)) or response.decision == option.id
      display[#display + 1] = (selected and '[x] ' or '[ ] ') .. clean(option.label)
      entry.rows[#display] = index
      for _, line in ipairs(lines(option.description or '')) do if line ~= '' then display[#display + 1] = '    ' .. line end end
    end
    if response.request.requestKind ~= 'question' then
      display[#display + 1] = ''
      display[#display + 1] = 'Only this request is answered. No standing permissions are changed.'
    end
    require('humanlayer.views').write(buffer, display)
    vim.bo[buffer].modified = false
  end
  if entry.window and vim.api.nvim_win_is_valid(entry.window) then vim.api.nvim_win_set_buf(entry.window, buffer) end
  status(entry)
  M.persist(entry)
end
local function show(entry)
  local current = vim.api.nvim_get_current_buf()
  if not entry.buffers[current] then
    for _, window in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if entry.buffers[vim.api.nvim_win_get_buf(window)] then entry.window = window; vim.api.nvim_set_current_win(window); M.render(entry); return entry end
    end
    local target
    for _, window in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.b[vim.api.nvim_win_get_buf(window)].humanlayer_request then target = window; break end
    end
    if target then vim.api.nvim_set_current_win(target) else vim.cmd('belowright split') end
  end
  entry.window = vim.api.nvim_get_current_win()
  M.render(entry)
  require('humanlayer.subscriptions').reconcile_sessions()
  return entry
end
function M.open(request, record, context_override)
  local context_value = context_override or require('humanlayer.store').context
  local id = key(context_value, request)
  for _, existing in pairs(M.entries) do
    if key(existing.draft.context, existing.response.request) == id and (not record or record.id == existing.draft.parent) then return show(existing) end
  end
  for fallback_id, fallback in pairs(M.unsaved) do
    if key(fallback.context, fallback.request.inspected) == id and (not record or record.id == fallback.parent) then
      record = vim.tbl_extend('force', fallback, { id = fallback.parent }); M.unsaved[fallback_id] = nil; break
    end
  end
  local draft = drafts.new(context_value, 'request:' .. request.sessionId, record)
  local response = require('humanlayer.request_response').restore(request, draft.request)
  local viewId = paths.id()
  local entry = { key = id .. ':' .. viewId, viewId = viewId, draft = draft, response = response, texts = {}, buffers = {}, winbars = {} }
  M.entries[entry.key] = entry
  entry.unwatch = require('humanlayer.store').watch(function() status(entry) end)
  choices_buffer(entry)
  return show(entry)
end
vim.api.nvim_create_autocmd('VimLeavePre', { callback = function() for _, entry in pairs(M.entries) do M.persist(entry) end end })
return M
