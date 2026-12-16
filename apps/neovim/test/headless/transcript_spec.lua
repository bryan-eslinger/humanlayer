local transcript = require('humanlayer.transcript')
local function event(id, kind, order, fields)
  return vim.tbl_extend('force', { id = id, kind = kind, order = order, state = 'persisted', parentToolUseId = vim.NIL }, fields)
end
local text = 'caf' .. string.char(195, 169) .. '\n# literal heading\n`````\nend\n'
local entities = {
  event('u', 'message', 1, { role = 'user', text = '# Question' }),
  event('think', 'thinking', 2, { text = 'Inspecting' }),
  event('a', 'toolCall', 3, { name = 'Explore A', toolUseId = 'a', inputText = text }),
  event('b', 'toolCall', 4, { name = 'Explore B', toolUseId = 'b', inputText = '{}' }),
  event('a1', 'message', 5, { role = 'assistant', text = 'Child A', parentToolUseId = 'a' }),
  event('b1', 'message', 6, { role = 'assistant', text = 'Child B', parentToolUseId = 'b' }),
  event('a2', 'toolCall', 7, { name = 'Read', toolUseId = 'inner', inputText = '{}', parentToolUseId = 'a' }),
  event('a3', 'message', 8, { role = 'assistant', text = 'Grandchild', parentToolUseId = 'inner' }),
  event('result', 'toolResult', 9, { toolUseId = 'a', text = text }),
  event('orphan', 'toolResult', 10, { toolUseId = vim.NIL, text = 'Unmatched result' }),
  event('answer', 'message', 11, { role = 'assistant', text = '**Answer**' }),
  event('later', 'thinking', 12, { text = 'New activity' }),
}
local p = transcript.project({ entities = entities })
assert(#p.message_starts == 2, 'Nested messages must not become message stops')
assert(p.starts.a1 < p.starts.b and p.starts.b1 > p.starts.b, 'Concurrent children belong to their own parent')
assert(#p.folds == 6, 'Activity groups and nested agents are separate native folds')
local location = transcript.resolve(p, 'result', 'text', 6)
assert(p.lines[location[1]] == '# literal heading')
assert(vim.deep_equal(transcript.source(p, location[1], location[2]), { id = 'result', field = 'text', byte = 6 }))
assert(not transcript.resolve(p, 'result', 'text', 4), 'UTF-8 continuation offsets must be rejected')
for byte = 0, #text do
  local point = transcript.resolve(p, 'result', 'text', byte)
  if point then assert(transcript.source(p, point[1], point[2]).byte == byte) end
end
assert(p.lines[p.locations.result.text[1].row - 1] == '``````text')
assert(not transcript.source(p, p.locations.result.text[1].row - 1, 0), 'Generated fences are not source locations')
local cycle = transcript.project({ entities = {
  event('x', 'toolCall', 1, { toolUseId = 'x', name = 'Cycle', inputText = 'x', parentToolUseId = 'y' }),
  event('y', 'toolCall', 2, { toolUseId = 'y', name = 'Cycle', inputText = 'y', parentToolUseId = 'x' }),
} })
assert(cycle.locations.x and cycle.locations.y, 'Cyclic ancestry must retain every body')
local orphan = transcript.project({ entities = {
  event('child', 'message', 1, { role = 'assistant', text = 'Orphaned child', parentToolUseId = 'missing' }),
} })
assert(#orphan.message_starts == 0 and #orphan.folds == 1 and orphan.locations.child, 'Known child ancestry must not become a top-level message stop when the call is missing')

local store = require('humanlayer.store')
local prior_state, prior_stale = store.state, store.stale
local sub = { subscriptionId = 'atomic', generation = 'one' }
store.begin_session('atomic', sub)
local seq = 0
local function send(part)
  seq = seq + 1
  return store.session_event(vim.tbl_extend('force', { sessionId = 'atomic', subscriptionId = 'atomic', generation = 'one', seq = seq, updateId = 'update' }, part))
end
send({ kind = 'begin', count = 1 })
send({ kind = 'chunk', index = 1, offset = 0, data = vim.json.encode(entities[1]), complete = true })
assert(not next(store.conversations.atomic.entities), 'Staged text must remain unpublished')
send({ kind = 'commit' })
local published = store.conversations.atomic.entities
send({ kind = 'begin', count = 2 })
assert(send({ kind = 'commit' }) == 'gap')
assert(store.conversations.atomic.entities == published and not store.conversations.atomic.staging)
send({ kind = 'begin', count = 1 })
assert(send({ kind = 'chunk', index = 1, offset = 5, data = '{}', complete = true }) == 'gap')
assert(store.conversations.atomic.entities == published)
send({ kind = 'begin', count = 1 })
store.status('offline')
assert(not store.conversations.atomic.staging and store.conversations.atomic.entities == published)
store.begin_session('atomic', { subscriptionId = 'atomic', generation = 'two' })
assert(send({ kind = 'commit' }) == 'ignored', 'Stale generations must not publish')
assert(store.conversations.atomic.entities == published)
store.conversations.atomic = nil
store.state, store.stale = prior_state, prior_stale
