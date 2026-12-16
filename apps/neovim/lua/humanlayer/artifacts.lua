local M = { interests = {}, buffers = {} }
local function store() return require('humanlayer.store') end
local function warn() vim.notify('Could not open this artifact. Reconnect and refresh its metadata; visual artifacts need appOrigin or a download link.', vim.log.levels.WARN) end
local function request(method, params, callback)
  if store().state ~= 'ready' then warn(); return end
  local context, epoch = vim.deepcopy(store().context), require('humanlayer.subscriptions').epoch
  require('humanlayer.bridge').request(method, params, function(err, result)
    if err or epoch ~= require('humanlayer.subscriptions').epoch or not vim.deep_equal(context, store().context) then warn(); return end
    callback(result)
  end)
end
function M.subscribe(id)
  local entry = M.interests[id]
  if not entry or entry.pending or entry.active or not require('humanlayer.subscriptions').ready then return end
  entry.pending = true
  local epoch = require('humanlayer.subscriptions').epoch
  require('humanlayer.bridge').request('artifact.subscribe', { taskId = id }, function(err, result)
    if epoch ~= require('humanlayer.subscriptions').epoch or M.interests[id] ~= entry then return end
    entry.pending = false
    if err then warn(); return end
    entry.active = true
    store().artifacts[id] = { subscription = result, seq = 0, entities = {}, stale = true }
  end)
end
function M.acquire(id, key)
  local entry = M.interests[id] or { owners = {} }
  M.interests[id] = entry
  entry.owners[key] = true
  require('humanlayer.subscriptions').acquire('artifact:' .. id)
  M.subscribe(id)
end
function M.release(id, key)
  local entry = M.interests[id]
  if not entry then return end
  entry.owners[key] = nil
  if next(entry.owners) then return end
  M.interests[id] = nil
  if require('humanlayer.subscriptions').ready then require('humanlayer.bridge').request('artifact.close', { taskId = id }, function() end) end
  store().artifacts[id] = nil
  require('humanlayer.subscriptions').release('artifact:' .. id)
end
function M.connected() for id in pairs(M.interests) do M.subscribe(id) end end
function M.disconnected()
  for id, entry in pairs(M.interests) do
    entry.pending, entry.active = false, false
    if store().artifacts[id] then store().artifacts[id].stale, store().artifacts[id].subscription = true, nil end
  end
  for _, buf in pairs(M.buffers) do if vim.api.nvim_buf_is_valid(buf) then vim.b[buf].humanlayer_artifact_stale = true end end
end
function M.reset()
  M.disconnected()
  for id in pairs(M.interests) do require('humanlayer.subscriptions').release('artifact:' .. id) end
  M.interests, M.buffers = {}, {}
end
function M.event(event)
  local detail = store().artifacts[event.taskId]
  local active = detail and detail.subscription
  if not active or active.subscriptionId ~= event.subscriptionId or active.generation ~= event.generation or event.seq <= detail.seq then return end
  if event.seq ~= detail.seq + 1 then
    detail.stale = true
    if M.interests[event.taskId] then M.interests[event.taskId].active = false; M.subscribe(event.taskId) end
  else
    detail.seq = event.seq
    if event.kind == 'snapshot' then detail.entities, detail.stale = event.entities, false else detail.stale = true end
  end
  store().changed()
end
function M.external(taskId, artifactId)
  vim.ui.select({ 'Open external viewer', 'Cancel' }, { prompt = 'Open artifact outside Neovim? The viewer uses your app login or a temporary download link.' }, function(choice)
    if choice ~= 'Open external viewer' then return end
    request('artifact.external', { taskId = taskId, artifactId = artifactId }, function(result)
      local argv = vim.deepcopy(require('humanlayer.config').values.externalOpener)
      if #argv == 0 then argv = { vim.fn.has('mac') == 1 and 'open' or 'xdg-open' } end
      table.insert(argv, result.url)
      local ok = pcall(vim.system, argv, { detach = true, stdout = false, stderr = false }, function(completed)
        if completed.code ~= 0 then vim.schedule(warn) end
      end)
      if not ok then warn() end
    end)
  end)
end
function M.comment(buf, first, last)
  local capture = vim.b[buf].humanlayer_artifact
  if not capture or not vim.deep_equal(vim.b[buf].humanlayer_artifact_context, store().context) then return end
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  if table.concat(lines, '\n') ~= vim.b[buf].humanlayer_artifact_text then
    vim.notify('Could not anchor edited artifact text. Reopen the captured artifact before commenting.', vim.log.levels.WARN); return
  end
  local start = 0
  for i = 1, first - 1 do start = start + #lines[i] + 1 end
  local finish = start + #table.concat(vim.list_slice(lines, first, last), '\n')
  request('artifact.freeze', { handle = capture.handle, start = start, ['end'] = finish }, function(metadata) require('humanlayer.comments').edit(metadata) end)
end
function M.retained(capture, mode)
  local key = require('humanlayer.state_paths').scope(store().context) .. ':' .. capture.handle
  local buf = M.buffers[key]
  if buf and vim.api.nvim_buf_is_valid(buf) then require('humanlayer.views').content(buf, mode); return buf end
  buf = require('humanlayer.views').buffer('humanlayer://artifact/' .. key)
  M.buffers[key] = buf
  local lines = vim.split(capture.content, '\n', { plain = true })
  require('humanlayer.views').write(buf, lines)
  local metadata = vim.deepcopy(capture)
  metadata.content = nil
  vim.b[buf].humanlayer_artifact = metadata
  vim.b[buf].humanlayer_artifact_context = vim.deepcopy(store().context)
  vim.b[buf].humanlayer_artifact_text = table.concat(lines, '\n')
  vim.bo[buf].filetype = vim.filetype.match({ filename = capture.fileName }) or 'text'
  vim.bo[buf].readonly, vim.bo[buf].modifiable = true, false
  vim.bo[buf].swapfile, vim.bo[buf].undofile, vim.bo[buf].modeline = false, false, false
  vim.api.nvim_create_autocmd({ 'BufWriteCmd', 'FileWriteCmd', 'FileAppendCmd' }, { buffer = buf, callback = function() error('Artifact buffers are captured review copies. Host files are not editable here.') end })
  require('humanlayer.review').bind(buf, capture.taskId)
  require('humanlayer.links').bind(buf, function() return capture.taskId end)
  M.acquire(capture.taskId, buf)
  vim.api.nvim_create_autocmd('BufWipeout', { buffer = buf, once = true, callback = function() M.release(capture.taskId, buf) end })
  vim.api.nvim_buf_create_user_command(buf, 'HumanLayerComment', function(opts) M.comment(buf, opts.line1, opts.line2) end, { range = true })
  vim.keymap.set('n', 'c', function() local line = vim.api.nvim_win_get_cursor(0)[1]; M.comment(buf, line, line) end, { buffer = buf })
  vim.keymap.set('x', 'c', ':HumanLayerComment<CR>', { buffer = buf })
  vim.api.nvim_buf_create_user_command(buf, 'HumanLayerArtifactRefresh', function() M.open(capture.taskId, capture.artifactId) end, {})
  vim.api.nvim_buf_create_user_command(buf, 'HumanLayerArtifactExternal', function() M.external(capture.taskId, capture.artifactId) end, {})
  vim.api.nvim_buf_create_user_command(buf, 'HumanLayerArtifactVersions', function()
    request('artifact.versions', { taskId = capture.taskId, artifactId = capture.artifactId }, function(result)
      vim.ui.select(result.archived, { prompt = 'Open an archived artifact version', format_item = function(row) return row.label end }, function(row) if row then M.open(capture.taskId, capture.artifactId, row.id) end end)
    end)
  end, {})
  vim.api.nvim_buf_create_user_command(buf, 'HumanLayerArtifactMatches', function()
    request('artifact.matches', { handle = capture.handle }, function(result)
      local matches = {}
      for _, row in ipairs(result) do table.insert(matches, row.id .. ': ' .. row.placement) end
      vim.notify(#matches > 0 and table.concat(matches, '\n') or 'No saved artifact threads')
    end)
  end, {})
  require('humanlayer.views').content(buf, mode)
  local function label()
    if not vim.api.nvim_buf_is_valid(buf) then return end
    local stale = store().state ~= 'ready' or not vim.deep_equal(vim.b[buf].humanlayer_artifact_context, store().context)
    vim.b[buf].humanlayer_artifact_stale = stale
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do vim.wo[win].winbar = (stale and 'Offline or account changed | ' or '') .. 'Captured artifact text | c comment | :HumanLayerReview | Refresh opens a new capture' end
  end
  local unwatch = store().watch(label)
  vim.api.nvim_create_autocmd('BufWipeout', { buffer = buf, once = true, callback = unwatch })
  vim.api.nvim_create_autocmd('BufWinEnter', { buffer = buf, callback = label })
  label()
  return buf
end
function M.open(taskId, artifactId, versionId)
  request('artifact.open', { taskId = taskId, artifactId = artifactId, versionId = versionId }, function(result)
    if result.visual then M.external(taskId, artifactId) else M.retained(result) end
  end)
end
return M
