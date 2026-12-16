local drafts = require('humanlayer.drafts')
local paths = require('humanlayer.state_paths')
local context = { accountId = 'draft-user', organizationId = 'org', environment = 'local', apiOrigin = 'http://localhost:8700', syncOrigin = 'http://localhost:8888' }
local draft = drafts.new(context, 'draft-session')
draft.text = '  exact text\n\ntrailing spaces  \n'
assert(drafts.save(draft))
local records = drafts.list(context, 'draft-session')
assert(#records == 1 and records[1].text == draft.text)
local directory = paths.drafts(context, 'draft-session')
assert(vim.uv.fs_stat(directory).mode % 512 == 448, 'Draft directories must be private')
assert(vim.uv.fs_stat(directory .. '/' .. records[1].id .. '.json').mode % 512 == 384, 'Draft files must be private')
for _, field in ipairs({ 'accountId', 'organizationId', 'environment', 'apiOrigin', 'syncOrigin' }) do
  local other = vim.deepcopy(context)
  other[field] = 'different'
  assert(#drafts.list(other, 'draft-session') == 0, 'Draft scope must isolate ' .. field)
end
assert(#drafts.list(context, '../draft-session') == 0, 'Session paths must be hashed')
local a, b = drafts.new(context, 'draft-session', records[1]), drafts.new(context, 'draft-session', records[1])
a.text, b.text = 'editor A', 'editor B'
assert(drafts.save(a) and drafts.save(b))
records = drafts.list(context, 'draft-session')
assert(#records == 2, 'Concurrent revision heads must be preserved, not last-writer-wins')
a.text = ''
assert(drafts.save(a))
records = drafts.list(context, 'draft-session')
assert(#records == 1 and records[1].text == 'editor B', 'Cleared revisions must not resurrect old text or clear another editor')
local before = b.parent
local original = vim.uv.fs_rename
vim.uv.fs_rename = function() return nil, 'injected failure' end
b.text = 'unsaved text'
assert(not drafts.save(b))
assert(b.text == 'unsaved text' and b.parent == before, 'Failed saves must retain text and the last committed revision')
vim.uv.fs_rename = original
assert(drafts.list(context, 'draft-session')[1].text == 'editor B')
assert(drafts.save(b))
vim.fn.writefile({ '{broken' }, directory .. '/' .. string.rep('f', 64) .. '.json')
assert(#drafts.list(context, 'draft-session') == 1, 'Corrupt state must not erase valid drafts')
assert(vim.fn.filereadable(directory .. '/' .. string.rep('f', 64) .. '.json') == 1)
b.submitted, b.outcome = 'exact submitted text', 'pending'
assert(drafts.save(b))
package.loaded['humanlayer.drafts'] = nil
local restored = require('humanlayer.drafts').list(context, 'draft-session')[1]
assert(restored.text == 'unsaved text' and restored.submitted == 'exact submitted text', 'Restore both newer text and the uncertain submitted text')
local fake = paths.drafts(context, 'symlink-session')
local outside = vim.fn.stdpath('state') .. '/outside'
vim.fn.mkdir(outside)
vim.fn.delete(fake, 'd')
assert(vim.uv.fs_symlink(outside, fake))
assert(not pcall(drafts.list, context, 'symlink-session'), 'Reject symbolic links in private draft paths')

local function fixture(session, value)
  local path = paths.drafts(context, session) .. '/' .. value.id .. '.json'
  local bytes = vim.json.encode(value)
  vim.fn.writefile({ bytes }, path, 'b')
  return path, bytes
end
for _, version in ipairs({ false, 1 }) do
  local session = 'legacy-' .. tostring(version)
  local legacy = { id = paths.id(), draftId = paths.id(), text = 'legacy text\n  preserved  ', time = 1 }
  if version then legacy.version = version end
  local path, bytes = fixture(session, legacy)
  local record = drafts.list(context, session)[1]
  assert(record and record.kind == 'message' and record.text == legacy.text)
  local restored = drafts.new(context, session, record)
  assert(drafts.save(restored) and restored.parent == legacy.id, 'Unchanged legacy restore must not create a migration revision')
  local editor_a, editor_b = drafts.new(context, session, record), drafts.new(context, session, record)
  editor_a.text, editor_b.text = 'migrated editor A', 'migrated editor B'
  assert(drafts.save(editor_a) and drafts.save(editor_b))
  local heads = drafts.list(context, session)
  assert(#heads == 2 and heads[1].parent == legacy.id and heads[2].parent == legacy.id, 'Migration preserves concurrent ancestry')
  assert(table.concat(vim.fn.readfile(path, 'b'), '\n') == bytes, 'Migration never rewrites original bytes')
  local encoded = vim.json.decode(table.concat(vim.fn.readfile(paths.drafts(context, session) .. '/' .. editor_a.parent .. '.json', 'b'), '\n'))
  assert(encoded.schemaVersion == 1 and encoded.kind == 'message' and encoded.payload.text == editor_a.text and encoded.version == nil)
end
local review_session = 'review:legacy-task'
local review = { version = 1, id = paths.id(), draftId = paths.id(), time = 1, text = 'review text',
  review = { id = 'comment', taskId = 'legacy-task', rootId = 'root', location = 'Reply to root' } }
local review_path, review_bytes = fixture(review_session, review)
local restored_review = drafts.new(context, review_session, drafts.list(context, review_session)[1])
assert(restored_review.review.rootId == 'root' and drafts.save(restored_review) and restored_review.parent == review.id)
restored_review.text = 'new review text'
assert(drafts.save(restored_review) and drafts.list(context, review_session)[1].review.rootId == 'root')
assert(table.concat(vim.fn.readfile(review_path, 'b'), '\n') == review_bytes)
for _, invalid in ipairs({
  { schemaVersion = 99, kind = 'message', payload = { text = 'future text' } },
  { schemaVersion = 1, kind = 'queue', payload = { text = 'wrong kind' } },
  { schemaVersion = 1, kind = 'message', payload = { text = 42 } },
  { schemaVersion = 1, kind = 'message', payload = { text = 'unsafe metadata', token = 'must not restore' } },
  { version = 8, text = 'unknown legacy version' },
  { version = 1, text = 'corrupt metadata', orchestrator = { projectId = 12 } },
}) do
  invalid.id, invalid.draftId, invalid.time = paths.id(), paths.id(), 1
  local path, bytes = fixture('invalid-records', invalid)
  assert(#drafts.list(context, 'invalid-records') == 0, 'Unknown versions/kinds and corrupt payloads must not enter editable state')
  assert(table.concat(vim.fn.readfile(path, 'b'), '\n') == bytes, 'Unsupported records stay byte-for-byte recoverable')
end
local unsafe = drafts.new(context, 'unsafe-metadata')
unsafe.text, unsafe.orchestrator = 'retained locally', { projectId = 'project', sessionId = 'session', signedUrl = 'https://example.test/?signature=secret' }
assert(not drafts.save(unsafe), 'Credentials and signed-link metadata must not enter new revisions')
