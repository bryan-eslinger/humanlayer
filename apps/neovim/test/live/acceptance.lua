local function run()
  local directory = assert(vim.env.HUMANLAYER_LIVE_DIRECTORY)
  local fixture = vim.json.decode(table.concat(vim.fn.readfile(directory .. '/fixture.json'), '\n'))
  vim.opt.runtimepath:prepend(assert(vim.env.HUMANLAYER_TEST_RUNTIME))
  vim.opt.runtimepath:append(assert(vim.env.HUMANLAYER_TEST_TELESCOPE))
  vim.opt.runtimepath:append(assert(vim.env.HUMANLAYER_TEST_PLENARY))
  vim.opt.runtimepath:append(assert(vim.env.HUMANLAYER_TEST_RENDER_MARKDOWN))
  vim.opt.runtimepath:append(assert(vim.env.HUMANLAYER_TEST_PARSERS))
  assert(require('telescope.pickers'))
  assert(require('humanlayer.markdown').check())
  vim.cmd('runtime plugin/humanlayer.lua')
  require('humanlayer').setup(vim.tbl_extend('force', fixture.config, { node = vim.env.HUMANLAYER_TEST_NODE or 'node' }))
  local store, bridge = require('humanlayer.store'), require('humanlayer.bridge')
  require('humanlayer.tree').open()
  assert(vim.wait(20000, function() return not store.stale end))
  assert(store.context.organizationId == fixture.organizationId)
  local function request(method, params)
    local done, result, failure = false, nil, nil
    bridge.request(method, params, function(err, value) failure, result, done = err, value, true end)
    assert(vim.wait(20000, function() return done end) and not failure, method .. ' did not complete')
    return result
  end
  local function save(evidence)
    vim.fn.writefile({ vim.json.encode(evidence) }, directory .. '/evidence.json')
  end
  local composer = require('humanlayer.composer')
  if vim.env.HUMANLAYER_LIVE_PHASE == 'restore' then
    local evidence = vim.json.decode(table.concat(vim.fn.readfile(directory .. '/evidence.json'), '\n'))
    local buffer = composer.open(evidence.sessionId)
    assert(composer.entries[buffer].draft.text == fixture.marker .. ': unsent restart check')
    if evidence.queueIds then
      local list = require('humanlayer.queue_view').open(evidence.sessionId)
      assert(vim.wait(20000, function() return require('humanlayer.queue_view').valid(list) end))
      assert(list.model.submitted.operationId == evidence.operationId)
      assert(list.model.outcome == 'accepted')
    else
      local read = request('workflow.inspect', { taskId = evidence.taskId, sessionId = evidence.sessionId })
      assert(read.next.sessionId == evidence.nextSessionId, 'Restart lost the existing next-phase identity')
    end
    bridge.shutdown()
    assert(vim.wait(5000, function() return bridge.child == nil end))
    return
  end
  vim.ui.select = function(_, options, callback)
    if options.prompt == 'Create the task shown in this preview?' then callback('Create task') else callback(nil) end
  end
  local guided = fixture.preset ~= 'freeform'
  local settings = { hostId = fixture.hostId, projectId = fixture.projectId, repositoryIdentity = fixture.repositoryIdentity, name = fixture.marker, preset = fixture.preset, agent = 'claude', provider = 'anthropic', model = fixture.model, effort = fixture.effort, permissionsMode = guided and 'bypass' or 'default' }
  local launch = require('humanlayer.launcher').edit(settings)
  local instruction = guided and 'Research a disposable text-only feature that writes a greeting. Keep all artifacts inside this task. Do not implement, install tools, publish, or commit. Do not advance phases automatically.' or 'In this disposable acceptance repository only, create ' .. fixture.marker .. '.txt containing "Neovim acceptance". Do not change other files, install tools, publish, or commit. Report any permission blocker. Then wait for feedback.'
  vim.api.nvim_buf_set_lines(launch.buffer, 0, -1, false, { instruction })
  vim.cmd('HumanLayerCreate')
  assert(vim.wait(60000, function() return launch.state == 'created' end))
  local task, session = launch.prepared.taskId, launch.prepared.sessionId
  -- Preserve fixture IDs even when subsequent agent/telemetry prerequisites fail.
  local evidence = { taskId = task, sessionId = session }
  save(evidence)
  assert(vim.wait(30000, function() return store.conversations[session] and next(store.conversations[session].entities) ~= nil end))
  if guided then
    local read = request('workflow.inspect', { taskId = task, sessionId = session })
    assert(read.current and read.next and read.next ~= vim.NIL, 'Initial workflow label or next phase is missing')
    local next_launch = require('humanlayer.launcher').edit(vim.tbl_extend('force', settings, { taskId = task, sessionId = session, target = read.next.label }), nil, { prompt = read.next.command .. ' .humanlayer/tasks/' .. read.task.slug })
    assert(next_launch, 'Could not open the next-phase launch draft')
    vim.api.nvim_set_current_buf(next_launch.buffer)
    vim.cmd('write')
    assert(vim.wait(20000, function() return next_launch.prepared ~= nil end))
    evidence.nextSessionId, evidence.nextLabel = next_launch.prepared.sessionId, read.next.label
    save(evidence)
    assert(vim.wait(60000, function() return next_launch.state == 'created' end))
    assert(request('workflow.inspect', { taskId = task, sessionId = session }).next.sessionId == evidence.nextSessionId)
  else
  local subscriptions, diff = require('humanlayer.subscriptions'), require('humanlayer.diff')
  subscriptions.acquire_diff(task)
  assert(vim.wait(90000, function()
    for _, file in ipairs(store.diffs[task] and store.diffs[task].files or {}) do if file.path == fixture.marker .. '.txt' then return true end end
    return false
  end), 'Disposable captured file missing; inspect local agent permissions without approving unrelated tools')
  local file
  for _, candidate in ipairs(store.diffs[task].files) do if candidate.path == fixture.marker .. '.txt' then file = candidate end end
  local view = diff.open(task, file)
  assert(vim.wait(20000, function() return diff.loaded(view) ~= nil end))
  vim.api.nvim_set_current_buf(view.buffers[2]); vim.cmd('HumanLayerComment')
  local comments, review = require('humanlayer.comments'), require('humanlayer.review')
  assert(vim.wait(20000, function() return comments.entries[vim.api.nvim_get_current_buf()] ~= nil end))
  local buffer = vim.api.nvim_get_current_buf()
  local entry = comments.entries[buffer]
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { fixture.marker .. ': inspect this captured line; do not resolve this thread or make further changes.' })
  vim.cmd('write')
  assert(vim.wait(20000, function() return entry.draft.outcome == 'saved' end))
  review.open(task)
  assert(vim.wait(20000, function() return store.reviews[task] and #store.reviews[task].entities > 0 end))
  local commentId = store.reviews[task].entities[1].id
  review.prepare(task)
  assert(vim.wait(20000, function() return require('humanlayer.feedback').entries[vim.api.nvim_get_current_buf()] ~= nil end))
  local preview = vim.api.nvim_get_current_buf()
  vim.cmd('write')
  assert(vim.wait(20000, function() local state = require('humanlayer.feedback').entries[preview].draft.outcome; return state == 'queued' or state == 'continued' end))
  assert(not store.reviews[task].entities[1].resolved)
  evidence.commentId = commentId
  save(evidence)
  -- Normal queue writes never deliver; race with a real drain fails rather than claiming acceptance.
  local queue = require('humanlayer.queue_view')
  local first, second, seed = queue.id(), queue.id(), queue.id()
  evidence.seedOperationId, evidence.seedIds = seed, { first, second }
  save(evidence)
  local seeded = request('queue.write', { sessionId = session, operationId = seed, changes = {
    { type = 'create', id = first, content = fixture.marker .. ': first pending note' },
    { type = 'create', id = second, content = fixture.marker .. ': second pending note' },
  }, delivery = { type = 'normal' } })
  assert(seeded.kind == 'accepted')
  local list = queue.open(session)
  assert(vim.wait(20000, function() return queue.valid(list) and #list.model.baseline == 2 end), 'Wait for an isolated queue without a competing drain')
  vim.v.errmsg = ''
  vim.api.nvim_feedkeys('ggddpggyyp', 'xt', false)
  assert(vim.v.errmsg == '', 'Native queue move/copy failed')
  queue.persist(list)
  assert(#list.model.rows == 3)
  vim.cmd('write')
  assert(vim.wait(20000, function() return list.model.outcome == 'accepted' end))
  evidence.operationId = list.model.submitted.operationId
  evidence.queueIds = list.model.submitted.order.desiredIds
  save(evidence)
  end
  local draft = composer.open(session)
  vim.api.nvim_buf_set_lines(draft, 0, -1, false, { fixture.marker .. ': unsent restart check' })
  assert(composer.persist(draft))
  local child = bridge.child; bridge.restart()
  assert(vim.wait(20000, function() return not store.stale and bridge.child ~= child end))
  assert(composer.entries[draft].draft.text == fixture.marker .. ': unsent restart check')
  save(evidence)
  bridge.shutdown()
  assert(vim.wait(5000, function() return bridge.child == nil end))
end
if pcall(run) then vim.cmd('qa!') else vim.cmd('cquit 1') end
