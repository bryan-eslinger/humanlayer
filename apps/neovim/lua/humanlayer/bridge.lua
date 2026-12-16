local M = { epoch = 0, attempts = 0, blocked = false, stopping = false, pending = {} }
local retry_delays = { 250, 500, 1000, 2000, 4000 }
local start
local function status(state)
  require('humanlayer.store').status(state)
end
local function cancel_timer()
  if M.timer then M.timer:stop(); M.timer:close(); M.timer = nil end
end
local function stop_child(after)
  cancel_timer()
  M.epoch = M.epoch + 1
  require('humanlayer.subscriptions').disconnected()
  if package.loaded['humanlayer.launcher'] then require('humanlayer.launcher').disconnected() end
  local pending = M.pending
  M.pending = {}
  for finish in pairs(pending) do finish({ code = -32000 }) end
  if not M.child then after(); return end
  -- Wait for the owned process to exit before starting its replacement.
  M.after_exit = after
  M.child.terminate()
end
function M.failed(error)
  local code = type(error) == 'table' and error.code or nil
  M.blocked = code == -32001 or code == -32002 or code == -32602
  if code == -32001 then status('auth-required')
  elseif code == -32002 then
    status('incompatible')
    vim.notify('Plugin and bridge versions do not match. Install matching Lua and bridge files, then restart Neovim.', vim.log.levels.ERROR)
  elseif code == -32602 then status('configuration-required')
  else status('offline') end
  if M.blocked then
    stop_child(function() end)
    return
  end
  stop_child(function()
    if M.stopping or M.attempts >= #retry_delays then return end
    M.attempts = M.attempts + 1
    local timer = vim.uv.new_timer()
    M.timer = timer
    timer:start(retry_delays[M.attempts], 0, vim.schedule_wrap(function()
      cancel_timer()
      if not M.stopping and not M.blocked then start() end
    end))
  end)
end
function M.request(method, params, callback)
  local child, epoch = M.child, M.epoch
  if not child then callback({ code = -32000 }); return end
  local done = false
  local timer = vim.uv.new_timer()
  local finish
  finish = function(err, result)
    if done then return end
    done = true
    timer:stop(); timer:close()
    M.pending[finish] = nil
    if epoch == M.epoch or method:match('^review%.') or method == 'queue.write' or method == 'session.sendPrompt' or method == 'request.respond' or method == 'tasks.create' or method == 'workflow.create' or method == 'tasks.rename' or method == 'tasks.archive' or method == 'session.interrupt' then callback(err, result) end
  end
  M.pending[finish] = true
  timer:start(20000, 0, vim.schedule_wrap(function()
    finish({ code = -32000 })
  end))
  local ok = child.request(method, params, function(err, result)
    vim.schedule(function() finish(err, result) end)
  end)
  if not ok then finish({ code = -32000 }) end
end
start = function()
  if M.child or M.stopping then return end
  if vim.fn.has('nvim-0.10') == 0 then
    M.blocked = true
    vim.notify('HumanLayer requires Neovim 0.10 or newer', vim.log.levels.ERROR)
    return
  end
  local config = require('humanlayer.config').values
  if vim.fn.executable(config.node) == 0 or vim.fn.filereadable(config.bridge) == 0 then
    M.blocked = true
    status('configuration-required')
    vim.notify('Could not start HumanLayer. Install Node 24+ and build the bridge, then restart it.', vim.log.levels.ERROR)
    return
  end
  M.epoch = M.epoch + 1
  local epoch = M.epoch
  status('connecting')
  local ok, child = pcall(vim.lsp.rpc.start, { config.node, config.bridge }, {
    notification = function(method, params)
      vim.schedule(function()
        if epoch ~= M.epoch then return end
        if method == 'overview.event' then require('humanlayer.subscriptions').event(params)
        elseif method == 'session.event' then require('humanlayer.subscriptions').session_event(params)
        elseif method == 'diff.event' then require('humanlayer.subscriptions').diff_event(params)
        elseif method == 'review.event' then require('humanlayer.review').event(params)
        elseif method == 'artifact.event' then require('humanlayer.artifacts').event(params)
        elseif method == 'queue.event' then require('humanlayer.queue_view').event(params)
        elseif method == 'search.event' then require('humanlayer.pickers.content').event(params)
        elseif method == 'bridge.disconnected' then
          M.failed({ code = params.state == 'auth-required' and -32001 or -32000 })
        end
      end)
    end,
    on_error = function()
      vim.schedule(function() if epoch == M.epoch then M.failed({ code = -32000 }) end end)
    end,
    on_exit = function()
      vim.schedule(function()
        M.child = nil
        local after = M.after_exit
        M.after_exit = nil
        if after then after()
        elseif epoch == M.epoch and not M.stopping then M.failed({ code = -32000 }) end
      end)
    end,
  })
  if not ok or not child then M.failed({ code = -32000 }); return end
  M.child = child
  M.instance_id = M.instance_id or require('humanlayer.state_paths').id()
  vim.fn.mkdir(vim.fn.stdpath('state'), 'p')
  M.request('bridge.initialize', { protocolVersion = 10, pluginVersion = '0.1.0', config = {
    stateRoot = vim.fn.stdpath('state'), instanceId = M.instance_id,
    environment = config.environment, apiOrigin = config.apiOrigin, syncOrigin = config.syncOrigin, appOrigin = config.appOrigin,
  } }, function(err, result)
    if err then M.failed(err); return end
    if result.protocolVersion ~= 10 then M.failed({ code = -32002 }); return end
    if result.state ~= 'ready' then M.failed({ code = -32001 }); return end
    require('humanlayer.store').identity(result.identity)
    require('humanlayer.subscriptions').connected()
  end)
end
function M.ensure()
  if not M.child and not M.timer and not M.blocked and not M.after_exit then start() end
end
function M.restart()
  M.blocked, M.stopping, M.attempts = false, false, 0
  status('connecting')
  stop_child(start)
end
function M.shutdown()
  M.stopping = true
  stop_child(function() end)
end
vim.api.nvim_create_autocmd('VimLeavePre', { callback = M.shutdown })
return M
