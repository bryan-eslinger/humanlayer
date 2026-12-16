local M = {}
local paths = require('humanlayer.state_paths')
local function kind(session)
  if session == 'launches' then return 'launch' end
  if session:match('^feedback:') then return 'feedback' end
  if session:match('^review:') then return 'review' end
  if session:match('^association:') then return 'association' end
  if session:match('^request:') then return 'request' end
  if session:match('^queue:') or session:match('^queue%-message:') then return 'queue' end
  return 'message'
end
local function payload(draft)
  return { text = draft.text, outcome = draft.outcome, submitted = draft.submitted, review = draft.review,
    association = draft.association, orchestrator = draft.orchestrator, submission = draft.submission, request = draft.request, queue = draft.queue, launch = draft.launch, feedback = draft.feedback }
end
local function signature(draft) return vim.json.encode(payload(draft)) end
local outcomes = { pending = true, unknown = true, rejected = true, queued = true, continued = true, saved = true }
local function fields(value, allowed)
  assert(type(value) == 'table')
  for key, item in pairs(value) do
    assert(allowed[key] and type(item) == allowed[key], 'Invalid draft metadata')
  end
end
local function validate(value, expected)
  fields(value, { text = 'string', outcome = 'string', submitted = 'string', review = 'table', association = 'boolean', orchestrator = 'table', submission = 'table', request = 'table', queue = 'table', launch = 'table', feedback = 'table' })
  assert(type(value.text) == 'string')
  assert(value.outcome == nil or outcomes[value.outcome])
  if expected == 'feedback' then
    fields(value.feedback, { taskId = 'string', sessionId = 'string', name = 'string', threadIds = 'table' })
    assert(value.feedback.taskId and value.feedback.sessionId and value.feedback.name and type(value.feedback.threadIds) == 'table')
    for key, id in pairs(value.feedback.threadIds) do assert(type(key) == 'number' and type(id) == 'string') end
  else assert(value.feedback == nil) end
  if expected == 'launch' then
    fields(value.launch, { input = 'table', state = 'string', prepared = 'table' })
    assert(({ editing = true, preparing = true, prepared = true, pending = true, unknown = true, rejected = true, created = true })[value.launch.state])
    fields(value.launch.input, { hostId = 'string', name = 'string', preset = 'string', projectId = 'string', repositoryIdentity = 'string', directory = 'string', agent = 'string', provider = 'string', model = 'string', effort = 'string', permissionsMode = 'string', taskId = 'string', sessionId = 'string', target = 'string' })
    local input = value.launch.input
    assert(input.hostId and input.agent and input.provider and input.model and input.permissionsMode)
    if value.launch.prepared then
      fields(value.launch.prepared, { preparationId = 'string', taskId = 'string', sessionId = 'string' })
      assert(value.launch.prepared.taskId and value.launch.prepared.sessionId)
    end
    if value.launch.state == 'pending' or value.launch.state == 'unknown' or value.launch.state == 'created' then assert(value.launch.prepared) end
  else assert(value.launch == nil) end
  if expected == 'queue' then require('humanlayer.queue_edit').validate(value.queue) else assert(value.queue == nil) end
  if expected == 'request' then
    require('humanlayer.request_response').validate(value.request)
  else assert(value.request == nil) end
  if expected == 'review' then
    fields(value.review, { id = 'string', taskId = 'string', handle = 'string', artifactHandle = 'string', artifactId = 'string', rootId = 'string', side = 'string', start = 'number', ['end'] = 'number', location = 'string', excerpt = 'string' })
    assert(type(value.review.id) == 'string' and type(value.review.taskId) == 'string' and type(value.review.location) == 'string')
  else assert(value.review == nil) end
  assert(value.association == nil or expected == 'association')
  if expected == 'association' then assert(value.association == true) end
  if value.orchestrator then
    assert(expected == 'message')
    fields(value.orchestrator, { projectId = 'string', sessionId = 'string' })
    assert(value.orchestrator.projectId and value.orchestrator.sessionId)
  end
  if value.submission then
    assert(expected == 'message' or expected == 'feedback')
    fields(value.submission, { id = 'string', mode = 'string', revision = 'string' })
    assert(value.submission.id and (value.submission.mode == 'normal' or value.submission.mode == 'interrupt'))
  end
  return value
end
local function decode(value, name, session)
  assert(type(value) == 'table' and type(value.id) == 'string' and name == value.id .. '.json')
  assert(type(value.draftId) == 'string' and type(value.time) == 'number')
  assert(value.parent == nil or type(value.parent) == 'string')
  local expected = kind(session)
  local data
  if value.schemaVersion ~= nil then
    assert(value.schemaVersion == 1 and value.kind == expected and value.version == nil)
    data = validate(value.payload, expected)
  else
    -- The original store used version=1 without a kind; pre-version records share that shape.
    assert((value.version == nil or value.version == 1) and value.kind == nil and value.payload == nil)
    data = validate(payload(value), expected)
  end
  return vim.tbl_extend('force', { id = value.id, draftId = value.draftId, parent = value.parent, time = value.time, kind = expected }, data)
end
local function warn()
  vim.notify('Could not read a saved draft. Its file is preserved; inspect your HumanLayer state directory.', vim.log.levels.WARN)
end
function M.list(context, session, quiet)
  local root = paths.drafts(context, session)
  local records, parents, issues = {}, {}, {}
  for name, kind in vim.fs.dir(root) do
    if kind == 'file' and name:match('^[a-f0-9]+%.json$') then
      local ok, record = pcall(function()
        local path = root .. '/' .. name
        assert(vim.uv.fs_lstat(path).type == 'file')
        local value = vim.json.decode(table.concat(vim.fn.readfile(path, 'b'), '\n'))
        return decode(value, name, session)
      end)
      if ok then records[record.id] = record else
        issues[#issues + 1] = { path = root .. '/' .. name, name = name }
        if not quiet then warn() end
      end
    end
  end
  for _, record in pairs(records) do if record.parent and records[record.parent] then parents[record.parent] = true end end
  local heads = {}
  for id, record in pairs(records) do
    if not parents[id] and (record.text ~= '' or record.launch or record.queue or record.request or record.association or record.submitted or (record.review and record.outcome ~= 'saved')) then table.insert(heads, record) end
  end
  table.sort(heads, function(a, b) if a.time ~= b.time then return a.time > b.time end return a.id > b.id end)
  table.sort(issues, function(a, b) return a.path < b.path end)
  return heads, issues
end
function M.new(context, session, record)
  local draft = { context = vim.deepcopy(context), session = session, parent = record and record.id,
    draftId = record and record.draftId or paths.id(), text = record and record.text or '',
    outcome = record and record.outcome, submitted = record and record.submitted, review = record and record.review,
    association = record and record.association, orchestrator = record and record.orchestrator, submission = record and record.submission, request = record and record.request, queue = record and record.queue, launch = record and record.launch, feedback = record and record.feedback }
  if record and record.kind then draft.saved_signature = signature(draft) end
  return draft
end
function M.save(draft)
  local current_signature = signature(draft)
  if draft.saved_signature == current_signature then return true end
  local temporary, fd
  local ok, err = pcall(function()
    local root = paths.drafts(draft.context, draft.session)
    local id = paths.id()
    local record = { schemaVersion = 1, kind = kind(draft.session), id = id, draftId = draft.draftId, parent = draft.parent,
      payload = validate(payload(draft), kind(draft.session)), time = os.time() * 1000 + (vim.uv.hrtime() % 1000) }
    local data = vim.json.encode(record)
    temporary = root .. '/' .. id .. '.tmp'
    fd = assert(vim.uv.fs_open(temporary, 'wx', 384))
    local offset = 0
    while offset < #data do
      local count = assert(vim.uv.fs_write(fd, data:sub(offset + 1), offset))
      assert(count > 0)
      offset = offset + count
    end
    assert(vim.uv.fs_fsync(fd))
    assert(vim.uv.fs_close(fd)); fd = nil
    assert(vim.uv.fs_rename(temporary, root .. '/' .. id .. '.json'))
    draft.parent = id
    draft.saved_signature = current_signature
  end)
  if fd then vim.uv.fs_close(fd) end
  if not ok then
    if temporary then vim.uv.fs_unlink(temporary) end
    vim.notify('Could not save the draft. Keep this buffer open and fix access to your HumanLayer state directory.', vim.log.levels.ERROR)
    return nil, err
  end
  return true
end
return M
