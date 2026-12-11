local drafts = require('humanlayer.drafts')
local context = { accountId = 'concurrent-user', organizationId = 'org', environment = 'local', apiOrigin = 'http://localhost:8700', syncOrigin = 'http://localhost:8888' }
local role = assert(vim.env.HUMANLAYER_TEST_WRITER)
if role == 'seed' then
  local draft = drafts.new(context, 'concurrent-session')
  draft.text = 'shared starting revision'
  assert(drafts.save(draft))
elseif role == 'verify' then
  local records = drafts.list(context, 'concurrent-session')
  assert(#records == 2, 'Both editor processes must retain their revision heads')
  local texts = { [records[1].text] = true, [records[2].text] = true }
  assert(texts['editor-A'] and texts['editor-B'], 'Neither editor may clobber the other editor draft')
else
  local records = drafts.list(context, 'concurrent-session')
  assert(#records == 1)
  local draft = drafts.new(context, 'concurrent-session', records[1])
  vim.fn.writefile({ 'ready' }, vim.env.HUMANLAYER_TEST_STATE .. '/ready-' .. role)
  assert(vim.wait(5000, function() return vim.fn.filereadable(vim.env.HUMANLAYER_TEST_STATE .. '/write-gate') == 1 end))
  draft.text = role
  assert(drafts.save(draft))
end
