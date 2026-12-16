local M = {}
local function store() return require('humanlayer.store') end
local function entry(...) return require('humanlayer.pickers.common').entry(...) end
function M.launch_drafts()
  local rows, context = {}, store().context
  if not context or not context.organizationId then return rows end
  local records, issues = require('humanlayer.drafts').list(context, 'launches', true)
  for _, record in ipairs(records) do
    local launch = record.launch
    local row = entry('launch:' .. record.id, (launch.input.name or 'Next session') .. ' / ' .. launch.state,
      { record.text, 'Restore only; nothing launches automatically.', record.submitted and 'Submitted prompt: ' .. record.submitted or 'Unsubmitted launch' })
    row.record = record; rows[#rows + 1] = row
  end
  for _, issue in ipairs(issues) do
    local row = entry(issue.path, 'Unreadable or unsupported launch draft', { 'The original file is preserved.', issue.path })
    row.issue = issue; rows[#rows + 1] = row
  end
  return rows
end
function M.requests()
  local rows = {}
  for _, row in ipairs(require('humanlayer.needs_you').entries()) do if row.request then rows[#rows + 1] = row end end
  return rows
end
function M.drafts()
  local context, rows = store().context, M.launch_drafts()
  if not context or not context.organizationId then return rows end
  local function collect(scope, label, session)
    local records, issues = require('humanlayer.drafts').list(context, scope, true)
    for _, record in ipairs(records) do
      local outcome = record.outcome == 'pending' and 'unknown' or record.outcome
      local suffix = outcome == 'unknown' and ' [Unconfirmed submission]' or ''
      local row = entry(scope .. ':' .. record.id, label .. suffix .. ' / ' .. record.id:sub(1, 8),
        { label .. suffix, record.text, 'Restore only - nothing sends automatically', 'Concurrent revision: ' .. record.id })
      row.record, row.scope, row.session = record, scope, session
      rows[#rows + 1] = row
    end
    for _, issue in ipairs(issues) do
      local row = entry(issue.path, label .. ' [Unreadable or unsupported draft]',
        { label, 'This draft could not be decoded. Its original file is preserved.', issue.path, 'Inspect this file manually; it will not be restored or submitted.' })
      row.issue = issue; rows[#rows + 1] = row
    end
    return records
  end
  for _, task in ipairs(store().tasks()) do
    collect('review:' .. task.task.id, task.task.name .. ' / Comment draft')
    collect('feedback:' .. task.task.id, task.task.name .. ' / Feedback draft')
    for _, session in ipairs(task.sessions) do
      local label = task.task.name .. ' / ' .. session.name
      collect(session.id, label .. ' / Message draft', session.id)
      collect('request:' .. session.id, label .. ' / Response draft', session.id)
      local lists = collect('queue:' .. session.id, label .. ' / Queue edits', session.id)
      local ids = {}
      for _, list in ipairs(lists) do
        for _, message in ipairs(list.queue.baseline) do ids[message.id] = true end
        for id in pairs(list.queue.editors or {}) do ids[id] = true end
      end
      for id in pairs(ids) do collect('queue-message:' .. session.id .. ':' .. id, label .. ' / Queued message edits', session.id) end
    end
  end
  table.sort(rows, function(a, b) return a.value < b.value end)
  return rows
end
function M.restore(row)
  if row.issue then
    local buffer = require('humanlayer.views').buffer('humanlayer://draft-issue/' .. require('humanlayer.state_paths').id())
    require('humanlayer.views').write(buffer, row.preview)
    require('humanlayer.views').content(buffer)
    return
  end
  local record = row.record
  if record.kind == 'message' then require('humanlayer.composer').restore(row.session, record)
  elseif record.kind == 'launch' then require('humanlayer.launcher').restore(record)
  elseif record.kind == 'request' then require('humanlayer.request_view').open(record.request.inspected, record, vim.deepcopy(store().context))
  elseif record.kind == 'review' then require('humanlayer.comments').edit(record.review, record)
  elseif record.kind == 'feedback' then require('humanlayer.feedback').open(record.feedback.taskId, record)
  elseif record.kind == 'queue' then
    local list = require('humanlayer.queue_view').open(row.session, not record.queue.messageId and record or nil)
    if list and record.queue.messageId then require('humanlayer.queue_message').open(list, record.queue.messageId, record) end
  end
end
function M.open(kind, task)
  if kind == 'threads' and not task then
    return require('humanlayer.pickers.common').open({ title = 'Choose task review', entries = require('humanlayer.pickers.tasks').entries,
      select = function(row) M.open('threads', row.value) end })
  end
  local function rows()
    if kind == 'requests' then return M.requests() end
    if kind == 'drafts' then return M.drafts() end
    if kind == 'queues' then
      local result = {}
      for _, row in ipairs(require('humanlayer.pickers.destinations').sessions()) do
        local session = store().entities['session:' .. row.value]
        row.display = row.display .. ' / Queue: ' .. (session.queuedCount or '?')
        row.ordinal = row.display; result[#result + 1] = row
      end
      return result
    end
    if kind == 'threads' then
      local detail, result = store().reviews[task], {}
      if not store().entities['task:' .. task] then return result end
      for _, thread in ipairs(detail and detail.entities or {}) do
        local row = entry(thread.id, (thread.resolved and '[Resolved] ' or '[Open] ') .. thread.location,
          { thread.location, thread.context, thread.excerpt, thread.text, 'Enter: open this thread; delivery and resolution remain separate actions' })
        row.thread = thread; result[#result + 1] = row
      end
      return result
    end
    return {
      entry('tasks', 'Find tasks'), entry('projects', 'Find projects'), entry('sessions', 'Find sessions'),
      entry('artifacts', 'Find artifacts'), entry('changes', 'Find captured changed files'),
      entry('needs_you', 'Open Needs you'), entry('requests', 'Inspect pending requests'), entry('queues', 'Browse queued messages'),
      entry('threads', 'Review threads'), entry('drafts', 'Recover drafts'), entry('hosts', 'Browse hosts'), entry('toggle', 'Toggle task tree'),
      entry('task_actions', 'Manage current task or session'),
      entry('workflow', 'Open current workflow and suggested next step'), entry('create', 'Create task'), entry('launch_drafts', 'Recover launch drafts'),
    }
  end
  local titles = { requests = 'Pending requests', queues = 'Session queues', threads = 'Review threads', drafts = 'Recover drafts for visible tasks', actions = 'HumanLayer actions' }
  return require('humanlayer.pickers.common').open({ title = titles[kind], entries = rows, local_only = kind == 'drafts' or kind == 'actions',
    acquire = kind == 'threads' and function(buffer) require('humanlayer.review').bind(buffer, task) end or nil,
    select = function(row, mode)
      if kind == 'requests' then require('humanlayer.requests').inspect(row.request)
      elseif kind == 'queues' then require('humanlayer.queue_view').open(row.value)
      elseif kind == 'drafts' then M.restore(row)
      elseif kind == 'threads' then
        local detail = store().reviews[task]
        if not detail or detail.stale then vim.notify('Refresh this review before opening a thread.', vim.log.levels.WARN); return end
        require('humanlayer.review').open_thread(task, row.value)
      else require('humanlayer.commands').run(row.value) end
    end })
end
return M
