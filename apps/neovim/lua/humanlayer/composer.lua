local M = { buffers = {}, entries = {}, unsaved = {} }
local drafts = require('humanlayer.drafts')
local function contents(buffer) return table.concat(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), '\n') end
local function status(buffer)
  local entry = M.entries[buffer]
  if not entry then return end
  local session = require('humanlayer.store').entities['session:' .. entry.id]
  local labels = { pending = 'Sending', unknown = 'Send unconfirmed - check history and queue', rejected = 'Not sent - draft retained', queued = 'Prompt queued', continued = 'Prompt sent' }
  local title = 'Draft to ' .. (session and session.name or entry.id):gsub('[%c]', ' '):gsub('%%', '%%%%')
  for _, win in ipairs(vim.fn.win_findbuf(buffer)) do
    entry.winbars = entry.winbars or {}
    if entry.winbars[win] == nil then entry.winbars[win] = vim.wo[win].winbar end
    vim.wo[win].winbar = title .. ' | :w sends/queues; :w! interrupts and sends | ' .. (labels[entry.draft.outcome] or 'Draft autosaves locally')
  end
end
function M.stop(id, context)
  if context and not vim.deep_equal(context, require('humanlayer.store').context) then
    vim.notify('Could not stop the agent. Reconnect this draft\'s account before stopping.', vim.log.levels.WARN); return
  end
  require('humanlayer.task_actions').run('session.interrupt', { sessionId = id, confirmed = true })
end
function M.persist(buffer)
  local entry = M.entries[buffer]
  if not entry or not vim.api.nvim_buf_is_valid(buffer) then return end
  entry.draft.text = contents(buffer)
  if entry.draft.outcome == 'pending' and not entry.pending then entry.draft.outcome = 'unknown' end
  return drafts.save(entry.draft)
end
function M.send(buffer, mode)
  local entry = M.entries[buffer]
  if not entry or entry.pending or entry.confirming or entry.validating then return end
  local store = require('humanlayer.store')
  if store.state ~= 'ready' or not vim.deep_equal(entry.draft.context, store.context) then
    vim.notify('Could not send the prompt. Reconnect the draft\'s account before sending.', vim.log.levels.WARN); return
  end
  local submitted = contents(buffer)
  local submitted_tick = vim.api.nvim_buf_get_changedtick(buffer)
  local child = require('humanlayer.bridge').child
  if not submitted:find('%S') then return end
  local function dispatch()
    if not vim.api.nvim_buf_is_valid(buffer) or child ~= require('humanlayer.bridge').child or store.state ~= 'ready' or store.stale or not vim.deep_equal(entry.draft.context, store.context) then
      vim.notify('Could not send the prompt. Reconnect the draft\'s account before sending.', vim.log.levels.WARN); return
    end
    local previous_submitted, previous_outcome, previous_submission = entry.draft.submitted, entry.draft.outcome, entry.draft.submission
    entry.draft.text, entry.draft.submitted, entry.draft.outcome = contents(buffer), submitted, 'pending'
    entry.draft.submission = { id = require('humanlayer.state_paths').id(), mode = mode, revision = entry.draft.parent }
    if not drafts.save(entry.draft) then
      entry.draft.submitted, entry.draft.outcome = previous_submitted, previous_outcome
      entry.draft.submission = previous_submission
      return
    end
    entry.pending = true
    vim.b[buffer].humanlayer_send_outcome = 'pending'
    status(buffer)
    require('humanlayer.bridge').request('session.sendPrompt', { sessionId = entry.id, text = submitted, mode = mode }, function(err, result)
      entry.pending = false
      local outcome = err and 'unknown' or (result and result.outcome or 'unknown')
      if outcome ~= 'queued' and outcome ~= 'continued' and outcome ~= 'rejected' then outcome = 'unknown' end
      local current = vim.api.nvim_buf_is_valid(buffer) and contents(buffer) or entry.draft.text
      entry.draft.outcome, entry.draft.text = outcome, current
      if outcome == 'queued' or outcome == 'continued' then
        entry.draft.submitted = nil
        entry.draft.submission = nil
        if current == submitted and vim.api.nvim_buf_is_valid(buffer) and vim.api.nvim_buf_get_changedtick(buffer) == submitted_tick then
          entry.draft.text = ''
          if vim.api.nvim_buf_is_valid(buffer) then vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { '' }) end
          vim.bo[buffer].modified = false
        end
      elseif outcome == 'rejected' then
        entry.draft.submitted, entry.draft.submission = nil, nil
      end
      drafts.save(entry.draft)
      if vim.api.nvim_buf_is_valid(buffer) then vim.b[buffer].humanlayer_send_outcome = outcome end
      status(buffer)
      if outcome == 'unknown' then
        vim.notify('Could not confirm the prompt was sent. Your text is saved; check the conversation and queued messages before sending again.', vim.log.levels.WARN)
      elseif outcome == 'rejected' then
        vim.notify('Could not send the prompt. Your draft is saved; check session access before retrying.', vim.log.levels.WARN)
      else vim.notify(outcome == 'queued' and 'Prompt queued' or 'Prompt sent') end
    end)
  end
  local function validated_dispatch()
    if not entry.draft.orchestrator then dispatch(); return end
    entry.validating = true
    require('humanlayer.bridge').request('orchestrator.validate', entry.draft.orchestrator, function(err)
      entry.validating = false
      if err then vim.notify('Could not initialize the orchestrator. Your draft is saved; check session access and project membership.', vim.log.levels.WARN); return end
      dispatch()
    end)
  end
  if entry.draft.submitted then
    entry.confirming = true
    vim.ui.select({ 'Cancel', 'Send again' }, { prompt = 'Check the conversation and queued messages first. Sending again can duplicate your prompt.' }, function(choice)
      entry.confirming = false
      if choice == 'Send again' and not entry.pending and vim.api.nvim_buf_is_valid(buffer) then validated_dispatch() end
    end)
  else validated_dispatch() end
end
local function create(id, context, record)
  local key = require('humanlayer.state_paths').scope(context) .. ':' .. id
  local buffer = vim.api.nvim_create_buf(true, false)
  local draft = drafts.new(context, id, record)
  if draft.outcome == 'pending' then draft.outcome = 'unknown' end
  vim.api.nvim_buf_set_name(buffer, 'humanlayer://composer/' .. id .. '/' .. draft.draftId)
  vim.bo[buffer].buftype, vim.bo[buffer].bufhidden = 'acwrite', 'hide'
  vim.bo[buffer].swapfile, vim.bo[buffer].undofile = false, false
  vim.bo[buffer].modeline = false
  vim.bo[buffer].filetype = 'markdown'
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, vim.split(draft.text, '\n', { plain = true }))
  M.entries[buffer] = { id = id, draft = draft }
  M.buffers[key] = buffer
  vim.b[buffer].humanlayer_send_outcome = draft.outcome
  require('humanlayer.subscriptions').acquire_session(id, 'composer:' .. buffer)
  require('humanlayer.subscriptions').acquire('composer:' .. buffer)
  vim.api.nvim_buf_attach(buffer, false, { on_lines = function()
    -- Disk persistence is independent of backend streaming and does not change editor text.
    vim.schedule(function() if vim.api.nvim_buf_is_valid(buffer) then M.persist(buffer) end end)
  end })
  vim.api.nvim_create_autocmd({ 'BufLeave', 'TextChanged', 'TextChangedI' }, { buffer = buffer, callback = function() M.persist(buffer) end })
  vim.api.nvim_create_autocmd('BufWriteCmd', { buffer = buffer, callback = function()
    M.send(buffer, vim.v.cmdbang == 1 and 'interrupt' or 'normal')
  end })
  vim.api.nvim_create_autocmd({ 'FileWriteCmd', 'FileAppendCmd' }, { buffer = buffer, callback = function()
    error('Use :write to send this draft; alternate destinations are disabled.')
  end })
  vim.api.nvim_create_autocmd('BufWinEnter', { buffer = buffer, callback = function() status(buffer) end })
  vim.api.nvim_create_autocmd('BufWinLeave', { buffer = buffer, callback = function()
    local win = vim.api.nvim_get_current_win()
    local bars = M.entries[buffer] and M.entries[buffer].winbars
    if bars and bars[win] ~= nil then vim.wo[win].winbar = bars[win]; bars[win] = nil end
  end })
  vim.api.nvim_create_autocmd('BufWipeout', { buffer = buffer, once = true, callback = function()
    if not M.persist(buffer) then M.unsaved[key] = M.entries[buffer].draft end
    require('humanlayer.subscriptions').release_session(id, 'composer:' .. buffer)
    require('humanlayer.subscriptions').release('composer:' .. buffer)
    M.buffers[key] = nil
    M.entries[buffer] = nil
  end })
  local actions = {
    send = { function() M.send(buffer, 'normal') end, 'Send prompt' },
    interrupt = { function() M.send(buffer, 'interrupt') end, 'Interrupt and send' },
    stop = { function() M.stop(id, draft.context) end, 'Stop agent without sending' },
  }
  for name, action in pairs(actions) do
    local key = require('humanlayer.config').values.composerMappings[name]
    if key and key ~= '' then vim.keymap.set('n', key, action[1], { buffer = buffer, desc = action[2] }) end
  end
  vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerSend', function() M.send(buffer, 'normal') end, {})
  vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerInterruptAndSend', function() M.send(buffer, 'interrupt') end, {})
  vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerStop', function() M.stop(id, draft.context) end, {})
  vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerTranscript', function() require('humanlayer.conversation').open(id) end, {})
  require('humanlayer.views').composer(require('humanlayer.conversation').open(id, false), buffer)
  status(buffer)
  require('humanlayer.subscriptions').reconcile_sessions()
  vim.notify('Draft edits autosave without writing. :w sends normally (queues while busy); :w! interrupts and sends now. Either sends immediately when idle.')
  if draft.submitted then vim.notify('This draft has an unconfirmed send. Check the conversation and queued messages before sending again.', vim.log.levels.WARN) end
  return buffer
end
function M.restore(id, record)
  local context = require('humanlayer.store').context
  for buffer, entry in pairs(M.entries) do
    if entry.id == id and entry.draft.parent == record.id and vim.deep_equal(context, entry.draft.context) then
      require('humanlayer.views').composer(require('humanlayer.conversation').open(id, false), buffer)
      return buffer
    end
  end
  return create(id, context, record)
end
function M.open(id, opened)
  local function finish(buffer) if buffer and opened then opened(buffer) end; return buffer end
  local context = require('humanlayer.store').context
  if not context then vim.notify('Connect your account before composing a prompt', vim.log.levels.WARN); return end
  local key = require('humanlayer.state_paths').scope(context) .. ':' .. id
  local buffer = M.buffers[key]
  if buffer and vim.api.nvim_buf_is_valid(buffer) then
    require('humanlayer.views').composer(require('humanlayer.conversation').open(id, false), buffer)
    status(buffer)
    return finish(buffer)
  end
  if M.unsaved[key] then
    local draft = M.unsaved[key]
    M.unsaved[key] = nil
    return finish(create(id, context, { id = draft.parent, draftId = draft.draftId, text = draft.text, outcome = draft.outcome, submitted = draft.submitted, submission = draft.submission, orchestrator = draft.orchestrator }))
  end
  local records = drafts.list(context, id)
  if #records <= 1 then return finish(create(id, context, records[1])) end
  vim.ui.select(records, { prompt = 'Choose a saved draft; other versions are preserved', format_item = function(record)
    return record.id:sub(1, 8) .. ' - ' .. record.text:gsub('\n', ' '):sub(1, 70)
  end }, function(record) if record then finish(create(id, context, record)) end end)
end
vim.api.nvim_create_autocmd('VimLeavePre', { callback = function()
  for buffer in pairs(M.entries) do M.persist(buffer) end
end })
return M
