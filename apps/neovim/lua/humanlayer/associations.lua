local M = {}
local drafts = require('humanlayer.drafts')
local function key(project) return 'association:' .. project end
function M.read(context, project)
  local records = drafts.list(context, key(project))
  for _, record in ipairs(records) do
    if record.text ~= records[1].text then return nil, 'conflict' end
  end
  if records[1] and records[1].text ~= '' then return records[1].text end
end
function M.set(context, project, session)
  assert(type(project) == 'string' and project ~= '')
  assert(session == nil or type(session) == 'string' and session ~= '')
  local records = drafts.list(context, key(project))
  if #records == 0 then records = { false } end
  -- Supersede every observed branch, but never overwrite a concurrent writer's revision.
  for _, record in ipairs(records) do
    local draft = drafts.new(context, key(project), record or nil)
    draft.text, draft.association = session or '', true
    if not drafts.save(draft) then return false end
  end
  return true
end
return M
