import assert from 'node:assert/strict'
import { test } from 'node:test'
import { setImmediate } from 'node:timers/promises'

import { uuidv7 } from 'uuidv7'

import { createQueue, type QueueSource } from '../../bridge/src/services/queue.ts'

const sessionId = uuidv7(),
	operationId = uuidv7(),
	messageId = uuidv7()
const input = {
	sessionId,
	operationId,
	changes: [{ type: 'update' as const, id: messageId, expected: 'baseline', content: 'Full\nmessage' }],
	delivery: { type: 'normal' as const },
}
const committed = { changes: 'committed' as const, delivery: { state: 'none' as const } }

test('queue polling cancels hidden and replaced subscriptions, rejecting late snapshots', async () => {
	const requests: { signal?: AbortSignal; finish: (value: { messages: [] }) => void }[] = []
	const events: unknown[] = []
	const queue = createQueue(
		{
			read: async (_session, signal) => new Promise((finish) => requests.push({ signal, finish })),
			write: async () => ({ kind: 'accepted', result: committed }),
			operation: async () => ({ result: committed }),
		},
		(event) => events.push(event),
	)
	const first = queue.open({ sessionId })
	await setImmediate()
	const request = requests[0]
	assert(request)
	const second = queue.open({ sessionId })
	assert.notEqual(first.subscriptionId, second.subscriptionId)
	assert(request.signal?.aborted)
	request.finish({ messages: [] })
	await setImmediate()
	assert.equal(events.length, 0)
	const current = requests[1]
	assert(current)
	current.finish({ messages: [] })
	await setImmediate()
	assert.deepEqual(events, [{ sessionId, ...second, seq: 1, messages: [] }])
	queue.closeAll()
	assert(current.signal?.aborted)
})

test('normal writes validate exact input, preserve durable identities, and only look up uncertainty', async () => {
	const writes: unknown[] = [],
		lookups: unknown[] = []
	let lost = false
	const source: QueueSource = {
		read: async () => ({ messages: [{ id: messageId, content: 'Full\nmessage', baseline: 'opaque' }] }),
		write: async (value) => {
			writes.push(value)
			if (lost) throw new Error('committed; response lost')
			return { kind: 'accepted', result: committed }
		},
		operation: async (value) => {
			lookups.push(value)
			return { result: lost ? null : committed }
		},
	}
	const queue = createQueue(source, () => {})
	assert.equal((await queue.read({ sessionId })).messages[0]?.content, 'Full\nmessage')
	assert.deepEqual(await queue.write(input), { kind: 'accepted', result: committed })
	assert.deepEqual(writes, [input])
	const selected = { ...input, delivery: { type: 'interrupt' as const, selectedId: messageId, expected: 'baseline' } }
	assert.deepEqual(await queue.write(selected), { kind: 'accepted', result: committed })
	assert.deepEqual(writes.pop(), selected)
	await assert.rejects(queue.write({ ...input, delivery: { type: 'selected', messageId } }))
	lost = true
	assert.deepEqual(await queue.write(input), { kind: 'unknown' })
	assert.deepEqual(await queue.operation({ sessionId, operationId }), { result: null })
	assert.equal(writes.length, 2)
	assert.deepEqual(lookups, [{ sessionId, operationId }])
	lost = false
	assert.deepEqual(await queue.operation({ sessionId, operationId }), { result: committed })
	assert.equal(writes.length, 2, 'Outcome lookup never resends a mutation')
})
