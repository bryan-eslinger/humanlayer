local M = { projections = {}, saved = {} }
local transcript = require('humanlayer.transcript')
local foldexpr = "v:lua.require'humanlayer.transcript_view'.foldexpr()"
function M.foldexpr()
  local p = M.projections[vim.api.nvim_get_current_buf()]
  local row = vim.v.lnum
  if not p then return 0 end
  return p.fold_starts[row] and ('>' .. p.depths[row]) or (p.depths[row] or 0)
end
local function anchor(p, row, col)
  if not p then return { row = row, col = col } end
  return transcript.source(p, row, col) or { id = p.rows[row], offset = row - (p.starts[p.rows[row]] or row), row = row, col = col }
end
local function position(p, old, a)
  if a.field then
    local point = transcript.resolve(p, a.id, a.field, a.byte)
    if point then return point end
  end
  if p.starts[a.id] then return { p.starts[a.id] + (a.offset or 0), a.col or 0 } end
  if old and a.id then
    local at
    for i, id in ipairs(old.events) do if id == a.id then at = i; break end end
    if at then
      for distance = 1, #old.events do
        for _, i in ipairs({ at - distance, at + distance }) do
          local id = old.events[i]
          if id and p.starts[id] then return { p.starts[id], 0 } end
        end
      end
    end
  end
  return { math.min(a.row or 1, #p.lines), a.col or 0 }
end
function M.save(win)
  local buffer = vim.api.nvim_win_get_buf(win)
  local p = M.projections[buffer]
  if not p then return end
  vim.api.nvim_win_call(win, function()
    local view, folds = vim.fn.winsaveview(), {}
    for _, fold in ipairs(p.folds) do
      folds[fold.id] = vim.fn.foldclosed(fold.first) == fold.first
      if folds[fold.id] then vim.api.nvim_win_set_cursor(win, { fold.first, 0 }); vim.cmd('silent! normal! zo') end
    end
    for i = #p.folds, 1, -1 do
      if folds[p.folds[i].id] then vim.api.nvim_win_set_cursor(win, { p.folds[i].first, 0 }); vim.cmd('silent! normal! zc') end
    end
    vim.fn.winrestview(view)
    M.saved[buffer] = M.saved[buffer] or {}
    M.saved[buffer][win] = { view = view, folds = folds, cursor = anchor(p, view.lnum, view.col), top = anchor(p, view.topline, 0), projection = p }
  end)
end
function M.restore(win, buffer)
  local saved = M.saved[buffer] and M.saved[buffer][win]
  local p = M.projections[buffer]
  if not saved or not p then return end
  vim.api.nvim_win_call(win, function()
    vim.wo.foldmethod, vim.wo.foldexpr, vim.wo.foldtext = 'expr', foldexpr, 'getline(v:foldstart)'
    vim.cmd('silent! normal! zx'); vim.cmd('silent! normal! zR')
    for i = #p.folds, 1, -1 do
      local fold = p.folds[i]
      if saved.folds[fold.id] ~= false then vim.api.nvim_win_set_cursor(win, { fold.first, 0 }); vim.cmd('silent! normal! zc') end
    end
    local cursor, top = position(p, saved.projection, saved.cursor), position(p, saved.projection, saved.top)
    local view = vim.deepcopy(saved.view)
    view.lnum, view.col, view.topline = cursor[1], cursor[2], top[1]
    vim.fn.winrestview(view)
  end)
end
function M.apply(buffer, p)
  local old = M.projections[buffer]
  p.fold_starts = {}
  for _, fold in ipairs(p.folds) do p.fold_starts[fold.first] = true end
  local windows = {}
  for _, win in ipairs(vim.fn.win_findbuf(buffer)) do
    vim.api.nvim_win_call(win, function()
      local view = vim.fn.winsaveview()
      local tail = old and #old.lines or vim.api.nvim_buf_line_count(buffer)
      local saved = { view = view, cursor = anchor(old, view.lnum, view.col), top = anchor(old, view.topline, 0), folds = {}, following = view.lnum >= tail or vim.fn.foldclosedend(view.lnum) == tail }
      windows[win] = saved
      -- A cached projection can predate this window's first display of the buffer.
      local configured = vim.wo.foldmethod == 'expr' and vim.wo.foldexpr == foldexpr
      for _, fold in ipairs(configured and old and old.folds or {}) do
        local closed = vim.fn.foldclosed(fold.first) == fold.first
        saved.folds[fold.id] = closed
        if closed then vim.api.nvim_win_set_cursor(win, { fold.first, 0 }); vim.cmd('silent! normal! zo') end
      end
    end)
  end
  local before = old and old.lines or {}
  local prefix, suffix = 0, 0
  while prefix < #before and prefix < #p.lines and before[prefix + 1] == p.lines[prefix + 1] do prefix = prefix + 1 end
  while suffix < #before - prefix and suffix < #p.lines - prefix and before[#before - suffix] == p.lines[#p.lines - suffix] do suffix = suffix + 1 end
  if prefix < #before or prefix < #p.lines then
    vim.bo[buffer].modifiable = true
    vim.api.nvim_buf_set_lines(buffer, prefix, old and #before - suffix or -1, false, vim.list_slice(p.lines, prefix + 1, #p.lines - suffix))
    vim.bo[buffer].modifiable = false
  end
  M.projections[buffer] = p
  for win, saved in pairs(windows) do
    vim.api.nvim_win_call(win, function()
      vim.wo.foldmethod = 'expr'
      vim.wo.foldexpr = foldexpr
      vim.wo.foldtext = 'getline(v:foldstart)'
      vim.wo.foldenable = true
      vim.cmd('silent! normal! zx')
      vim.cmd('silent! normal! zR')
      for i = #p.folds, 1, -1 do
        local fold = p.folds[i]
        if saved.folds[fold.id] ~= false then
          vim.api.nvim_win_set_cursor(win, { fold.first, 0 })
          vim.cmd('silent! normal! zc')
        end
      end
      local cursor, top = position(p, old, saved.cursor), position(p, old, saved.top)
      saved.view.lnum, saved.view.col, saved.view.topline = math.min(cursor[1], #p.lines), cursor[2], top[1]
      vim.fn.winrestview(saved.view)
      if saved.following then
        local folded_tail = vim.fn.foldclosed(#p.lines)
        vim.api.nvim_win_set_cursor(win, { folded_tail >= 0 and folded_tail or #p.lines, 0 })
        vim.cmd('silent! normal! zb')
      end
    end)
  end
  require('humanlayer.markdown').refresh(buffer)
end
function M.motion(buffer, direction)
  local p = M.projections[buffer]
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local target
  for _, start in ipairs(p.message_starts) do
    if direction > 0 and start > row then target = start; break end
    if direction < 0 and start < row then target = start end
  end
  if target then vim.api.nvim_win_set_cursor(0, { target, 0 }) end
end
return M
