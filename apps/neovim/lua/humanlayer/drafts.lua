local M = {}
local paths = require('humanlayer.state_paths')
local function warn()
  vim.notify('Could not read a saved draft. Its file is preserved; inspect your HumanLayer state directory.', vim.log.levels.WARN)
end
function M.list(context, session)
  local root = paths.drafts(context, session)
  local records, parents = {}, {}
  for name, kind in vim.fs.dir(root) do
    if kind == 'file' and name:match('^[a-f0-9]+%.json$') then
      local ok, record = pcall(function()
        local path = root .. '/' .. name
        assert(vim.uv.fs_lstat(path).type == 'file')
        local value = vim.json.decode(table.concat(vim.fn.readfile(path, 'b'), '\n'))
        assert(value.version == 1 and type(value.id) == 'string' and name == value.id .. '.json')
        assert(type(value.text) == 'string' and type(value.draftId) == 'string' and type(value.time) == 'number')
        assert(value.parent == nil or type(value.parent) == 'string')
        assert(value.submitted == nil or type(value.submitted) == 'string')
        assert(value.outcome == nil or type(value.outcome) == 'string')
        return value
      end)
      if ok then records[record.id] = record else warn() end
    end
  end
  for _, record in pairs(records) do if record.parent and records[record.parent] then parents[record.parent] = true end end
  local heads = {}
  for id, record in pairs(records) do
    if not parents[id] and (record.text ~= '' or record.association or record.submitted or (record.review and record.outcome ~= 'saved')) then table.insert(heads, record) end
  end
  table.sort(heads, function(a, b) if a.time ~= b.time then return a.time > b.time end return a.id > b.id end)
  return heads
end
function M.new(context, session, record)
  return { context = vim.deepcopy(context), session = session, parent = record and record.id,
    draftId = record and record.draftId or paths.id(), text = record and record.text or '',
    outcome = record and record.outcome, submitted = record and record.submitted, review = record and record.review,
    association = record and record.association, orchestrator = record and record.orchestrator }
end
function M.save(draft)
  local signature = vim.json.encode({ draft.text, draft.outcome or '', draft.submitted or '', draft.review or {}, draft.association or false, draft.orchestrator or {} })
  if draft.saved_signature == signature then return true end
  local temporary, fd
  local ok, err = pcall(function()
    local root = paths.drafts(draft.context, draft.session)
    local id = paths.id()
    local record = { version = 1, id = id, draftId = draft.draftId, parent = draft.parent,
      text = draft.text, outcome = draft.outcome, submitted = draft.submitted, review = draft.review, association = draft.association, orchestrator = draft.orchestrator, time = os.time() * 1000 + (vim.uv.hrtime() % 1000) }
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
    draft.saved_signature = signature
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
