if vim.g.loaded_humanlayer then return end
vim.g.loaded_humanlayer = true
vim.api.nvim_create_user_command('HumanLayer', function(opts)
  require('humanlayer.commands').run(opts.args == '' and 'open' or opts.args)
end, {
  nargs = '?',
  complete = function() return { 'workflow', 'launch_drafts', 'open', 'tree', 'toggle', 'tasks', 'projects', 'sessions', 'artifacts', 'changes', 'requests', 'queues', 'threads', 'drafts', 'actions', 'task_actions', 'needs_you', 'hosts', 'create', 'archived', 'review', 'orchestrator', 'queue', 'search', 'search_conversations', 'search_artifacts', 'search_code', 'restart' } end,
  desc = 'Browse HumanLayer tasks',
})
