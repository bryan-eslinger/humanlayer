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
