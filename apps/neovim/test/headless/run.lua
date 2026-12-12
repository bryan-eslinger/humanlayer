local function run()
  assert(vim.fn.has('nvim-0.10') == 1, 'Neovim 0.10+ is required')
  vim.opt.runtimepath:prepend(assert(vim.env.HUMANLAYER_TEST_RUNTIME))
  vim.opt.runtimepath:append(assert(vim.env.HUMANLAYER_TEST_TELESCOPE))
  vim.opt.runtimepath:append(assert(vim.env.HUMANLAYER_TEST_PLENARY))
  assert(pcall(require, 'telescope.pickers'), 'Telescope and plenary.nvim must be installed')
  vim.cmd('runtime plugin/humanlayer.lua')
  assert(package.loaded['humanlayer.bridge'] == nil, 'Plugin registration must not eagerly start the bridge')
  if vim.env.HUMANLAYER_TEST_SUITE == 'smoke' then
    dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/smoke_spec.lua')
  elseif vim.env.HUMANLAYER_TEST_SUITE == 'conversation-restore' then
    dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/conversation_restore_spec.lua')
  elseif vim.env.HUMANLAYER_TEST_SUITE == 'launch' then
    dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/launch_smoke_spec.lua')
  elseif vim.env.HUMANLAYER_TEST_SUITE == 'launch-restore' then
    dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/launch_restore_spec.lua')
  elseif vim.env.HUMANLAYER_TEST_SUITE == 'draft-concurrency' then
    dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/concurrent_drafts_spec.lua')
  elseif vim.env.HUMANLAYER_TEST_SUITE == 'diff' then
    dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/diff_smoke_spec.lua')
  elseif vim.env.HUMANLAYER_TEST_SUITE == 'review' then
    dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/review_smoke_spec.lua')
  elseif vim.env.HUMANLAYER_TEST_SUITE == 'review-restore' then
    dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/review_restore_spec.lua')
  elseif vim.env.HUMANLAYER_TEST_SUITE == 'artifact' then
    dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/artifact_smoke_spec.lua')
  elseif vim.env.HUMANLAYER_TEST_SUITE == 'artifact-restore' then
    dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/artifact_restore_spec.lua')
  else
    dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/overview_spec.lua')
    dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/drafts_spec.lua')
    dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/conversation_spec.lua')
    dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/attention_spec.lua')
    dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/management_spec.lua')
    dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/diff_spec.lua')
    dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/comments_spec.lua')
    dofile(assert(vim.env.HUMANLAYER_TEST_SPEC) .. '/artifacts_spec.lua')
  end
end
local ok, err = xpcall(run, debug.traceback)
if not ok then
  vim.api.nvim_err_writeln(err)
  vim.cmd('cquit 1')
else vim.cmd('qa!') end
