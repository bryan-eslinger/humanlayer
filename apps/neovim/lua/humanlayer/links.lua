local M = {}
local function warn() vim.notify('Could not open this file in the task workspace. Use captured changes or configure an explicit local workspaceRoots entry for this task; remote files are not available through the editor working directory.', vim.log.levels.WARN) end
function M.target()
  local line, col = vim.api.nvim_get_current_line(), vim.api.nvim_win_get_cursor(0)[2] + 1
  local start = 1
  while true do
    local first, last, value = line:find('%[[^%]]*%]%(([^)]+)%)', start)
    if not first then break end
    if col >= first and col <= last then return value end
    start = last + 1
  end
  return vim.fn.expand('<cfile>'):gsub('^`', ''):gsub('`$', '')
end
function M.file(taskId, target)
  if not taskId or not target or target == '' or target:find('[%c]') or target:find('://', 1, true) then warn(); return end
  local store = require('humanlayer.store')
  local task = store.entities['task:' .. taskId]
  local slug, artifact = target:match('%.humanlayer/tasks/([^/]+)/(.+)$')
  if slug then
    if not task or not task.slug or slug ~= task.slug then warn(); return end
  elseif target:match('^artifacts/') then artifact = target:sub(11)
  elseif not target:find('/', 1, true) and target:match('%.m[da][rkw]*$') then artifact = target end
  if artifact then
    if artifact:find('..', 1, true) or artifact:sub(1, 1) == '/' then warn(); return end
    local context, epoch = vim.deepcopy(store.context), require('humanlayer.subscriptions').epoch
    require('humanlayer.bridge').request('artifact.resolve', { taskId = taskId, fileName = artifact }, function(err, result)
      if err or epoch ~= require('humanlayer.subscriptions').epoch or not vim.deep_equal(context, store.context) then warn(); return end
      require('humanlayer.artifacts').open(result.taskId, result.artifactId)
    end)
    return
  end
  local root = require('humanlayer.config').values.workspaceRoots[taskId]
  if not root then warn(); return end
  root = vim.uv.fs_realpath(root)
  if not root then warn(); return end
  local path, line = target:match('^(.-):(%d+)$')
  path = path or target
  local absolute = (path:sub(1, 1) == '/' or path:match('^%a:[/\\]')) and path or root .. '/' .. path
  local resolved = vim.uv.fs_realpath(absolute)
  if not resolved or resolved:sub(1, #root + 1) ~= root .. '/' or not vim.uv.fs_stat(resolved) or vim.uv.fs_stat(resolved).type ~= 'file' then warn(); return end
  vim.cmd('silent keepalt hide edit ' .. vim.fn.fnameescape(resolved))
  if line then vim.api.nvim_win_set_cursor(0, { math.min(tonumber(line), vim.api.nvim_buf_line_count(0)), 0 }) end
end
function M.external(target)
  if not target or not target:match('^https?://') or target:find('[%c%s]') then warn(); return end
  local authority = target:match('^https?://([^/]+)')
  if not authority or authority:find('@', 1, true) then warn(); return end
  local argv = vim.deepcopy(require('humanlayer.config').values.externalOpener)
  if #argv == 0 then argv = { vim.fn.has('mac') == 1 and 'open' or 'xdg-open' } end
  argv[#argv + 1] = target
  local ok = pcall(vim.system, argv, { detach = true, stdout = false, stderr = false }, function(result) if result.code ~= 0 then vim.schedule(warn) end end)
  if not ok then warn() end
end
function M.bind(buf, task)
  local context = vim.deepcopy(require('humanlayer.store').context)
  vim.keymap.set('n', 'gf', function() if not vim.deep_equal(context, require('humanlayer.store').context) then warn(); return end; M.file(task(), M.target()) end, { buffer = buf, desc = 'Open task artifact or workspace file' })
  vim.keymap.set('n', 'gx', function() M.external(M.target()) end, { buffer = buf, desc = 'Open external link' })
end
return M
