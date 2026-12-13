local M = {}
function M.scope(context)
  assert(context and context.accountId and context.organizationId and context.environment and context.apiOrigin and context.syncOrigin,
    'Connect your account before opening a draft')
  return vim.fn.sha256(vim.json.encode({ context.environment, context.apiOrigin, context.syncOrigin, context.accountId, context.organizationId }))
end
function M.id()
  return vim.fn.sha256(tostring(vim.uv.hrtime()) .. ':' .. vim.fn.getpid() .. ':' .. tostring(math.random()))
end
local function private(path)
  local stat = vim.uv.fs_lstat(path)
  if not stat then
    vim.uv.fs_mkdir(path, 448)
    stat = assert(vim.uv.fs_lstat(path))
  end
  assert(stat.type == 'directory', 'Draft directory must not be a symbolic link')
  assert(vim.uv.fs_chmod(path, 448))
end
function M.drafts(context, session)
  local parent = vim.fn.stdpath('state')
  vim.fn.mkdir(parent, 'p')
  local root = parent .. '/humanlayer'
  private(root)
  root = root .. '/' .. M.scope(context)
  private(root)
  root = root .. '/drafts'
  private(root)
  root = root .. '/' .. vim.fn.sha256(session)
  private(root)
  return root
end
return M
