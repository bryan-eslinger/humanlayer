local M = {}
local function label(text) return (text:gsub('[%c]', ' ')) end
local function split(text)
  local lines = {}
  for line in (text .. '\n'):gmatch('(.-)\n') do lines[#lines + 1] = line end
  return lines
end
local function parent(event) return type(event.parentToolUseId) == 'string' and event.parentToolUseId or nil end
function M.project(session)
  local p = { lines = {}, folds = {}, message_starts = {}, locations = {}, rows = {}, depths = {}, events = {}, starts = {} }
  local function line(text, id)
    p.lines[#p.lines + 1] = text
    p.rows[#p.lines] = id
  end
  local function body(event, field, literal)
    local text = event[field]
    local fence = '```'
    if literal then
      for run in text:gmatch('`+') do if #run >= #fence then fence = string.rep('`', #run + 1) end end
      line(fence .. 'text', event.id)
    end
    local offset = 0
    p.locations[event.id] = p.locations[event.id] or {}
    local locations = {}
    p.locations[event.id][field] = locations
    for _, value in ipairs(split(text)) do
      line(value, event.id)
      locations[#locations + 1] = { row = #p.lines, startByte = offset, endByte = offset + #value }
      offset = offset + #value + 1
    end
    if literal then line(fence, event.id) end
  end
  local events, calls, children = {}, {}, {}
  for _, event in pairs(session.entities or {}) do events[#events + 1] = event end
  table.sort(events, function(a, b) return a.order < b.order or (a.order == b.order and a.id < b.id) end)
  for _, event in ipairs(events) do if event.kind == 'toolCall' and event.toolUseId ~= '' then calls[event.toolUseId] = event end end
  -- Reject ancestry cycles instead of losing their text in a recursive branch.
  local function owner(event)
    local candidate = calls[parent(event)]
    local seen = { [event.id] = true }
    local current = candidate
    while current do
      if seen[current.id] then return nil end
      seen[current.id] = true
      current = calls[parent(current)]
    end
    return candidate
  end
  local roots = {}
  for _, event in ipairs(events) do
    local ancestor = owner(event)
    if ancestor then
      children[ancestor.id] = children[ancestor.id] or {}
      table.insert(children[ancestor.id], event)
    else roots[#roots + 1] = event end
  end
  local results = {}
  for _, event in ipairs(events) do if event.kind == 'toolResult' and type(event.toolUseId) == 'string' then results[event.toolUseId] = true end end
  local render
  local function group(items, nested)
    local activity
    local function finish()
      if activity then
        activity.last = #p.lines
        local names = {}
        for i = 1, math.min(3, #activity.names) do names[#names + 1] = activity.names[i] end
        p.lines[activity.first] = 'Activity - ' .. table.concat(names, ', ') .. (#activity.names > 3 and (' and ' .. (#activity.names - 3) .. ' more') or '')
        activity.names = nil
        activity = nil
      end
    end
    for _, event in ipairs(items) do
      local work = event.kind == 'thinking' or event.kind == 'toolCall' or event.kind == 'toolResult'
      if work and not activity then
        activity = { id = 'activity:' .. event.id, first = #p.lines + 1, names = {} }
        p.folds[#p.folds + 1] = activity
        line('Activity', event.id)
      elseif not work then finish() end
      if activity then
        activity.names[#activity.names + 1] = event.kind == 'toolCall' and label(event.name) or event.kind == 'thinking' and 'Thinking' or 'Tool result'
      end
      if not nested and parent(event) and not calls[parent(event)] then
        local fold = { id = 'orphan:' .. event.id, first = #p.lines + 1 }
        p.folds[#p.folds + 1] = fold
        line('Subagent - Parent tool not captured', event.id)
        render(event, true)
        fold.last = #p.lines
      else render(event, nested) end
    end
    finish()
  end
  render = function(event, nested)
    p.events[#p.events + 1] = event.id
    p.starts[event.id] = #p.lines + 1
    local first = #p.lines + 1
    if event.kind == 'message' then
      if not nested then p.message_starts[#p.message_starts + 1] = first end
      line((event.role == 'user' and 'You' or event.role == 'assistant' and 'Agent' or 'Session') .. (event.state == 'partial' and ' (incomplete)' or '') .. ':', event.id)
      body(event, 'text', false)
    elseif event.kind == 'toolCall' then
      line(label(event.name) .. (results[event.toolUseId] and ' - Complete' or ' - Waiting for result'), event.id)
      body(event, 'inputText', true)
    else
      line(event.kind == 'thinking' and 'Thinking:' or event.kind == 'toolResult' and 'Tool result:' or 'Session:', event.id)
      body(event, 'text', event.kind == 'toolResult')
    end
    if children[event.id] then
      local fold = { id = 'agent:' .. event.id, first = #p.lines + 1 }
      p.folds[#p.folds + 1] = fold
      line('Subagent: ' .. label(event.name) .. (results[event.toolUseId] and ' - Complete' or ' - Waiting for result'), event.id)
      group(children[event.id], true)
      fold.last = #p.lines
    end
    line('', event.id)
  end
  group(roots, false)
  if #p.lines == 0 then line('No messages', nil) end
  table.sort(p.folds, function(a, b) return a.first < b.first end)
  for _, fold in ipairs(p.folds) do
    for row = fold.first, fold.last do p.depths[row] = (p.depths[row] or 0) + 1 end
  end
  return p
end
function M.resolve(p, id, field, byte)
  for _, location in ipairs((p.locations[id] or {})[field] or {}) do
    if byte >= location.startByte and byte <= location.endByte then
      local col = byte - location.startByte
      local text = p.lines[location.row]
      local value = text:byte(col + 1)
      if not value or value < 128 or value >= 192 then return { location.row, col } end
      return nil
    end
  end
end
function M.source(p, row, col)
  local id = p.rows[row]
  for field, locations in pairs(p.locations[id] or {}) do
    for _, location in ipairs(locations) do
      if location.row == row then
        local byte = location.startByte + math.min(col, location.endByte - location.startByte)
        if M.resolve(p, id, field, byte) then return { id = id, field = field, byte = byte } end
      end
    end
  end
end
return M
