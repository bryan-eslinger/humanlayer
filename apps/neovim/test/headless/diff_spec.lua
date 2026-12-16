local diff, store, subscriptions = require('humanlayer.diff'), require('humanlayer.store'), require('humanlayer.subscriptions')
local old_bridge = package.loaded['humanlayer.bridge']
local root = vim.fn.tempname()
vim.fn.mkdir(root, 'p', 448)
local calls, staged, defer_callback = {}, nil, nil
package.loaded['humanlayer.bridge'] = {
  ensure = function() end,
  request = function(method, params, callback)
    table.insert(calls, { method = method, params = params })
    if method == 'diff.display' then
      if defer_callback == true then defer_callback = function() callback(nil, staged) end
      else callback(nil, staged) end
    elseif method == 'diff.subscribe' then callback(nil, { subscriptionId = 'diff-sub', generation = 'diff-generation' })
    elseif method == 'review.freeze' then callback({ code = -32004 })
    else callback(nil, {}) end
  end,
}
store.diffs, subscriptions.diffs = {}, {}
store.diff_unavailable = {}
subscriptions.ready = true
local fixture = vim.json.decode(table.concat(vim.fn.readfile(vim.env.HUMANLAYER_TEST_DIFF), '\n'))
local function stage(number, old, new)
  local comparison = { handle = 'comparison-' .. number, taskId = 'task', repoId = 'repo', path = 'src/new.lua', prevPath = 'src/old.lua', versionId = 'version-' .. number, oldHash = vim.fn.sha256(old), newHash = vim.fn.sha256(new) }
  staged = vim.deepcopy(comparison)
  staged.oldPath, staged.newPath = root .. '/' .. number .. '-old', root .. '/' .. number .. '-new'
  for path, content in pairs({ [staged.oldPath] = old, [staged.newPath] = new }) do
    local fd = assert(vim.uv.fs_open(path, 'w', 384)); assert(vim.uv.fs_write(fd, content, 0)); assert(vim.uv.fs_close(fd))
  end
  return comparison
end
local previous_tab, previous_windows = vim.api.nvim_get_current_tabpage(), vim.api.nvim_tabpage_list_wins(0)
local original_autoread = vim.o.autoread
vim.o.autoread = true
local view = diff.open('task', fixture.file)
assert(calls[#calls].method == 'diff.open', 'Opening acquires the body interest through the centralized manager')
local first = stage(1, fixture.baseline.content, fixture.version.content)
diff.update({ viewId = view.id, availability = 'ready', comparison = first })
assert(view.buffers and #vim.api.nvim_tabpage_list_wins(view.tab) == 2)
assert(vim.deep_equal(previous_windows, vim.api.nvim_tabpage_list_wins(previous_tab)), 'Surrounding splits stay untouched')
for _, win in ipairs(vim.api.nvim_tabpage_list_wins(view.tab)) do assert(vim.wo[win].diff and vim.wo[win].scrollbind and vim.wo[win].cursorbind) end
for _, buf in ipairs(view.buffers) do
  assert(not vim.bo[buf].modifiable and vim.bo[buf].readonly and not vim.bo[buf].swapfile and not vim.bo[buf].undofile and not vim.bo[buf].modeline, vim.inspect({ modifiable = vim.bo[buf].modifiable, readonly = vim.bo[buf].readonly, swapfile = vim.bo[buf].swapfile, undofile = vim.bo[buf].undofile, modeline = vim.bo[buf].modeline }))
  assert(vim.bo[buf].filetype == 'lua' and vim.bo[buf].buftype == '')
end
assert(vim.bo[view.buffers[1]].fileformat == 'dos')
assert(diff.loaded(view).handle == first.handle)
assert(vim.api.nvim_buf_get_lines(view.buffers[2], 0, -1, false)[1] == 'local new = true')
local backup, writebackup = vim.o.backup, vim.o.writebackup
vim.o.backup, vim.o.writebackup = true, true
vim.api.nvim_buf_call(view.buffers[2], function()
  assert(not pcall(vim.cmd, 'write! ' .. root .. '/forbidden-copy'))
  assert(not pcall(vim.cmd, 'write! >> ' .. root .. '/forbidden-copy'))
end)
assert(vim.fn.filereadable(root .. '/forbidden-copy') == 0 and vim.fn.filereadable(view.paths[2] .. '~') == 0, 'Write interception creates no alternate copies or backups')
vim.o.backup, vim.o.writebackup = backup, writebackup
local second = stage(2, 'base update\n', 'current update is longer\n')
diff.update({ viewId = view.id, availability = 'ready', comparison = second })
assert(diff.loaded(view).handle == first.handle, 'Incoming captures do not silently replace reviewed bytes')
diff.refresh(view)
local refreshed = vim.wait(2000, function() local loaded = diff.loaded(view); return loaded and loaded.handle == second.handle end)
assert(refreshed, 'Autoread must reload both clean buffers and associate exact contents: ' .. vim.inspect({ first = vim.api.nvim_buf_get_lines(view.buffers[1], 0, -1, false), second = vim.api.nvim_buf_get_lines(view.buffers[2], 0, -1, false), old = vim.b[view.buffers[1]].humanlayer_comparison, new = vim.b[view.buffers[2]].humanlayer_comparison, status = view.status, displayed = view.displayed, autoread = vim.bo[view.buffers[1]].autoread, modified = vim.bo[view.buffers[1]].modified }))
assert(vim.o.autoread == true)
vim.o.autoread = false
local prompts = 0
local decline = vim.api.nvim_create_autocmd('FileChangedShell', { callback = function() prompts = prompts + 1; vim.v.fcs_choice = '' end })
local third = stage(3, 'another base\n', 'another version, with a different length\n')
diff.update({ viewId = view.id, availability = 'ready', comparison = third })
diff.refresh(view)
local declined = vim.wait(2000, function() return prompts >= 2 end)
assert(declined, 'Autoread disabled uses normal external-change handling: ' .. vim.inspect({ prompts = prompts, global = vim.go.autoread, old_ar = vim.api.nvim_get_option_value('autoread', { buf = view.buffers[1] }), new_ar = vim.api.nvim_get_option_value('autoread', { buf = view.buffers[2] }), displayed = view.displayed, loaded = diff.loaded(view) }))
assert(diff.loaded(view).handle == second.handle, 'Waiting-for-reload buffers cannot acquire the latest comparison')
require('humanlayer.comments').open(view, view.buffers[2], 1, 1)
assert(calls[#calls].method == 'review.freeze' and calls[#calls].params.handle == second.handle, 'A comment on deferred reload freezes loaded bytes, not the newest stream row')
vim.api.nvim_exec_autocmds('FileChangedShellPost', { buffer = view.buffers[1] })
assert(vim.b[view.buffers[1]].humanlayer_comparison.handle == second.handle)
vim.api.nvim_del_autocmd(decline)
for _, buf in ipairs(view.buffers) do vim.api.nvim_buf_call(buf, function() vim.cmd('edit') end) end
assert(diff.loaded(view).handle == third.handle, 'Explicit normal reload advances metadata with contents')
local fourth = stage(4, 'new base\n', 'new version\n')
vim.bo[view.buffers[2]].modifiable = true
vim.api.nvim_buf_set_lines(view.buffers[2], 0, -1, false, { 'local unsaved edit' })
local before = #calls
diff.update({ viewId = view.id, availability = 'ready', comparison = fourth })
assert(#calls == before, 'Modified or modifiable review copies defer backing-file replacement')
assert(table.concat(vim.fn.readfile(view.paths[2]), '\n') == 'another version, with a different length')
assert(diff.loaded(view) == nil)
vim.api.nvim_buf_call(view.buffers[2], function() vim.cmd('edit!') end)
vim.bo[view.buffers[2]].modifiable = false
vim.o.autoread = true
diff.refresh(view)
local resolved = vim.wait(2000, function() local loaded = diff.loaded(view); return loaded and loaded.handle == fourth.handle end)
assert(resolved, vim.inspect({ displayed = view.displayed, old = vim.b[view.buffers[1]].humanlayer_read_comparison, new = vim.b[view.buffers[2]].humanlayer_read_comparison, oldLines = vim.api.nvim_buf_get_lines(view.buffers[1], 0, -1, false), newLines = vim.api.nvim_buf_get_lines(view.buffers[2], 0, -1, false), status = view.status, global = vim.go.autoread, old_ar = vim.api.nvim_get_option_value('autoread', { buf = view.buffers[1] }), new_ar = vim.api.nvim_get_option_value('autoread', { buf = view.buffers[2] }), disk = vim.fn.readfile(view.paths[2]) }))
local fifth = stage(5, 'staged base\n', 'staged version\n')
defer_callback = true
diff.update({ viewId = view.id, availability = 'ready', comparison = fifth })
diff.refresh(view)
vim.bo[view.buffers[1]].modifiable = true
local finish = defer_callback
defer_callback = nil
finish()
assert(table.concat(vim.fn.readfile(view.paths[1]), '\n') == 'new base', 'Edits enabled during asynchronous staging prevent installation too')
vim.bo[view.buffers[1]].modifiable = false
diff.refresh(view)
assert(vim.wait(2000, function() local loaded = diff.loaded(view); return loaded and loaded.handle == fifth.handle end))
diff.update({ viewId = view.id, availability = 'waiting' })
assert(diff.loaded(view).handle == fifth.handle, 'Incomplete updates retain a complete comparison')
local old_generation = store.diffs.task.subscription.generation
subscriptions.disconnected()
assert(vim.b[view.buffers[1]].humanlayer_diff_status:find('stale'))
subscriptions.connected()
subscriptions.diff_event({ taskId = 'task', subscriptionId = 'obsolete', generation = old_generation, seq = 999, kind = 'snapshot', files = {} })
assert(store.diffs.task.seq == 0, 'Obsolete generation is ignored')
require('humanlayer.task_actions').invalidate('task')
assert(view.historical and vim.b[view.buffers[1]].humanlayer_diff_status:find('Historical'))
before = #calls
diff.update({ viewId = view.id, availability = 'ready', comparison = first })
assert(#calls == before, 'Archive invalidation cannot refresh a historical snapshot')
for _, buf in ipairs(view.buffers) do vim.api.nvim_buf_delete(buf, { force = true }) end
assert(vim.wait(1000, function() return diff.views[view.id] == nil end))
local empty = diff.open('task-empty', { repoId = 'repo', path = 'empty.txt' })
local empty_comparison = stage(6, '', '\n')
diff.update({ viewId = empty.id, availability = 'ready', comparison = empty_comparison })
assert(diff.loaded(empty).oldHash == vim.fn.sha256('') and diff.loaded(empty).newHash == vim.fn.sha256('\n'), 'Empty sides differ from a single empty line')
local bom = stage(7, '\239\187\191old without newline', 'new without newline')
diff.update({ viewId = empty.id, availability = 'ready', comparison = bom })
diff.refresh(empty)
assert(vim.wait(2000, function() local loaded = diff.loaded(empty); return loaded and loaded.handle == bom.handle end), 'BOM and missing final newline preserve exact association')
diff.reset()
vim.o.autoread = original_autoread
package.loaded['humanlayer.bridge'] = old_bridge
vim.fn.delete(root, 'rf')
