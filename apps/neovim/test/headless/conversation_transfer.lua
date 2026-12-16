return function(fixture)
  local subscriptions = require('humanlayer.subscriptions')
  local detail = require('humanlayer.store').conversations[fixture.sessionId]
  local seq = detail.seq
  local update = 'test:' .. tostring(seq)
  local function send(part)
    seq = seq + 1
    subscriptions.session_event(vim.tbl_extend('force', part, {
      sessionId = fixture.sessionId, subscriptionId = fixture.subscriptionId,
      generation = fixture.generation, seq = seq, updateId = update,
    }))
  end
  send({ kind = 'begin', count = #fixture.entities })
  for index, entity in ipairs(fixture.entities) do
    local bytes, offset = vim.json.encode(entity), 0
    while offset < #bytes do
      local last = math.min(offset + 24000, #bytes)
      while last < #bytes and bytes:byte(last + 1) >= 128 and bytes:byte(last + 1) < 192 do last = last - 1 end
      send({ kind = 'chunk', index = index, offset = offset, data = bytes:sub(offset + 1, last), complete = last == #bytes })
      offset = last
    end
  end
  send({ kind = 'commit' })
  vim.wait(10)
end
