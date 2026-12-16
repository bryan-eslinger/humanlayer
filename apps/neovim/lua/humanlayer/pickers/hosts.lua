local M = {}
function M.entries()
  local entries = {}
  for _, host in pairs(require('humanlayer.store').entities) do
    if host.kind == 'host' then
      local label = host.name .. ' [' .. (host.online and 'Online' or 'Offline') .. '] - ' .. tostring(require('humanlayer.hosts').freshness(host))
      entries[#entries + 1] = require('humanlayer.pickers.common').entry(host.id, label, require('humanlayer.hosts').lines(host))
    end
  end
  table.sort(entries, function(a, b) return a.ordinal < b.ordinal end)
  return entries
end
function M.open()
  return require('humanlayer.pickers.common').open({ title = 'Find hosts', entries = M.entries, tick = true,
    select = function(row) require('humanlayer.hosts').open(row.value) end })
end
return M
