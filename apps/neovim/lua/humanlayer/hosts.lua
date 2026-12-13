local M = { buffers = {} }
local function clean(value) return (tostring(value):gsub('[%c]', ' ')) end
local function available(value) return type(value) == 'number' end
local function bytes(value) return available(value) and string.format('%.1f GiB', value / 1073741824) or 'Unavailable' end
function M.freshness(host, now)
  if require('humanlayer.store').stale then return 'Disconnected - retained sample' end
  if not host.online then return 'Offline - retained sample' end
  if not available(host.capturedAt) then return 'Telemetry unavailable' end
  local age = (now or os.time() * 1000) - host.capturedAt
  return (age >= 60000 or age < 0) and 'Stale sample' or 'Fresh sample'
end
function M.lines(host, now)
  now = now or os.time() * 1000
  local freshness = M.freshness(host, now)
  local age = available(host.capturedAt) and tostring(math.max(0, math.floor((now - host.capturedAt) / 1000))) .. 's ago' or 'Unavailable'
  local lines = { clean(host.name), host.online and 'Host online' or 'Host offline', tostring(freshness), 'Captured: ' .. age,
    'CPU: ' .. (available(host.cpuPct) and string.format('%.1f%%', host.cpuPct) or 'Unavailable'),
    'Memory: ' .. bytes(host.memUsedBytes) .. ' / ' .. bytes(host.memTotalBytes),
    'Disk free: ' .. bytes(host.diskFreeBytes) .. ' / ' .. bytes(host.diskTotalBytes),
    'Metrics describe the captured sample, not guaranteed current load.', '',
    'Active sessions' .. (host.partial and ' (partial list)' or '') .. ' - sampled count: ' .. (available(host.sessionCount) and host.sessionCount or 'Unavailable') }
  local store = require('humanlayer.store')
  for _, id in ipairs(host.activeSessionIds) do
    local session = store.entities['session:' .. id]
    if session then
      local task = store.entities['task:' .. session.taskId]
      table.insert(lines, clean(task and task.name or 'Task unavailable') .. ' / ' .. clean(session.name) .. ' [' .. clean(session.status) .. ']')
      table.insert(lines, '  Activity: ' .. clean(session.activity or 'Unavailable') .. (available(session.lastActivityAt) and ' - ' .. math.max(0, math.floor((now - session.lastActivityAt) / 1000)) .. 's ago' or ''))
    else table.insert(lines, 'Session details unavailable in your task scope') end
  end
  if #host.activeSessionIds == 0 then table.insert(lines, host.partial and 'Session identities unavailable' or 'No active sessions in this sample') end
  table.insert(lines, '')
  table.insert(lines, 'c / :HumanLayerCreate: create a task on this host')
  return lines
end
function M.open(id)
  local store, views = require('humanlayer.store'), require('humanlayer.views')
  local buffer = M.buffers[id]
  if not buffer or not vim.api.nvim_buf_is_valid(buffer) then
    buffer = views.buffer('humanlayer://host/' .. id)
    M.buffers[id] = buffer
    local function render()
      local host = store.entities['host:' .. id]
      if not vim.api.nvim_buf_is_valid(buffer) then return end
      local positions = {}
      for _, window in ipairs(vim.fn.win_findbuf(buffer)) do
        vim.api.nvim_win_call(window, function() positions[window] = vim.fn.winsaveview() end)
      end
      views.write(buffer, host and M.lines(host) or { 'Host unavailable', 'Refresh the host list before creating a task.' })
      for window, position in pairs(positions) do
        if vim.api.nvim_win_is_valid(window) then vim.api.nvim_win_call(window, function() vim.fn.winrestview(position) end) end
      end
    end
    local release = store.watch(render)
    local timer = vim.uv.new_timer()
    timer:start(1000, 1000, vim.schedule_wrap(render))
    local create = function() require('humanlayer.launcher').start(id) end
    vim.keymap.set('n', 'c', create, { buffer = buffer, desc = 'Create task on this host' })
    vim.api.nvim_buf_create_user_command(buffer, 'HumanLayerCreate', create, {})
    vim.api.nvim_create_autocmd('BufWipeout', { buffer = buffer, once = true, callback = function()
      release(); timer:stop(); timer:close(); M.buffers[id] = nil
      require('humanlayer.subscriptions').release('host:' .. buffer)
    end })
    require('humanlayer.subscriptions').acquire('host:' .. buffer)
    render()
  end
  views.content(buffer)
  return buffer
end
return M
