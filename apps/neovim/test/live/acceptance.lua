local function run()
  local directory = assert(vim.env.HUMANLAYER_LIVE_DIRECTORY)
  local fixture = vim.json.decode(table.concat(vim.fn.readfile(directory .. '/fixture.json'), '\n'))
  vim.opt.runtimepath:prepend(assert(vim.env.HUMANLAYER_TEST_RUNTIME))
  vim.opt.runtimepath:append(assert(vim.env.HUMANLAYER_TEST_TELESCOPE))
  vim.opt.runtimepath:append(assert(vim.env.HUMANLAYER_TEST_PLENARY))
  assert(require('telescope.pickers'))
  vim.cmd('runtime plugin/humanlayer.lua')
  require('humanlayer').setup(vim.tbl_extend('force', fixture.config, { node = vim.env.HUMANLAYER_TEST_NODE or 'node' }))
  local store, bridge = require('humanlayer.store'), require('humanlayer.bridge')
  require('humanlayer.tree').open()
  assert(vim.wait(20000, function() return not store.stale end))
  assert(store.context.organizationId == fixture.organizationId)
  vim.ui.select = function(_, options, callback)
    if options.prompt == 'Create the task shown in this preview?' then callback('Create task') else callback(nil) end
  end
  local launch = require('humanlayer.launcher').edit({ hostId = fixture.hostId, projectId = fixture.projectId, repositoryIdentity = fixture.repositoryIdentity, name = fixture.marker, preset = 'freeform', agent = 'claude', provider = 'anthropic', model = fixture.model, permissionsMode = 'default' })
  vim.api.nvim_buf_set_lines(launch.buffer, 0, -1, false, { 'In this disposable acceptance repository only, create ' .. fixture.marker .. '.txt containing "Neovim acceptance". Do not change other files, install tools, publish, or commit. Report any permission blocker. Then wait for feedback.' })
  vim.cmd('HumanLayerCreate')
  assert(vim.wait(60000, function() return launch.state == 'created' end))
  local task, session = launch.prepared.taskId, launch.prepared.sessionId
  -- Preserve fixture IDs even when subsequent agent/telemetry prerequisites fail.
  vim.fn.writefile({ vim.json.encode({ taskId = task, sessionId = session }) }, directory .. '/evidence.json')
  assert(vim.wait(30000, function() return store.conversations[session] and next(store.conversations[session].entities) ~= nil end))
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
  local composer = require('humanlayer.composer')
  local draft = composer.open(session)
  vim.api.nvim_buf_set_lines(draft, 0, -1, false, { fixture.marker .. ': unsent restart check' })
  assert(composer.persist(draft))
  local child = bridge.child; bridge.restart()
  assert(vim.wait(20000, function() return not store.stale and bridge.child ~= child end))
  assert(composer.entries[draft].draft.text == fixture.marker .. ': unsent restart check')
  vim.fn.writefile({ vim.json.encode({ taskId = task, sessionId = session, commentId = commentId }) }, directory .. '/evidence.json')
  bridge.shutdown()
  assert(vim.wait(5000, function() return bridge.child == nil end))
end
if pcall(run) then vim.cmd('qa!') else vim.cmd('cquit 1') end
