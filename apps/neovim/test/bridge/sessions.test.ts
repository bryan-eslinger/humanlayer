import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { test } from 'node:test'
import { setImmediate } from 'node:timers/promises'

import { projectConversation, type ConversationRow } from '../../bridge/src/adapters/conversation.ts'
import { sessionSource } from '../../bridge/src/adapters/sessions.ts'
import { createSessions, type SessionEvent, type SessionSource } from '../../bridge/src/services/sessions.ts'

const rows: ConversationRow[] = [
	{
		id: 'message-1',
		event_type: 'message',
		role: 'user',
		created_at: '1',
		content: 'Keep the exact text\n  including indentation',
	},
	{
		id: 'message-2',
		event_type: 'message',
		role: 'assistant',
		created_at: '2',
		content: 'Reading the files\nHistory stays readable',
	},
	{
		id: 'tool-1',
		event_type: 'tool_call',
		created_at: '3',
		tool_call_id: 'call-1',
		tool_name: 'Read',
		tool_input_json: '{"path":"file"}',
	},
	{
		id: 'result-1',
		event_type: 'tool_result',
		created_at: '4',
		tool_result_for_id: 'call-1',
		tool_result_content: 'large result\n'.repeat(10000),
	},
]

test('conversation normalization matches the Lua fixture; large tool payloads are on demand', async () => {
	const fixture = JSON.parse(
		await readFile(new URL('../fixtures/protocol/conversation.json', import.meta.url), 'utf8'),
	)
	const projection = projectConversation(rows)
	assert.deepEqual(projection.entities, fixture.entities)
	assert(JSON.stringify(projection.entities).length < 1000)
	assert.equal(projection.details.get('tool-1')?.result, rows[3]?.tool_result_content)
	assert.equal(projection.details.get('tool-1')?.input, '{"path":"file"}')
	const error = projectConversation([...rows.slice(0, 3), { ...rows[3], tool_result_content: 'Error: read failed' }])
	assert.equal(error.entities[2]?.status, 'Reported error')
	assert.equal(error.details.get('tool-1')?.error, 'Error: read failed')
})

test('session lifecycle emits ordered complete entities, catches tool-only updates, and ignores obsolete followers', async () => {
	const followers: Array<{ signal: AbortSignal; publish: (rows: ConversationRow[]) => void }> = []
	const events: SessionEvent[] = []
	const service = createSessions(
		{
			follow: async (_, signal, publish) => {
				followers.push({ signal, publish })
				publish(rows)
			},
			send: async () => ({ kind: 'continued' }),
		},
		(event) => events.push(event),
		() => assert.fail('Unexpected follower failure'),
	)
	const first = service.open({ sessionId: 's1' })
	assert.equal(events.length, 0, 'Snapshot must follow the open response')
	await setImmediate()
	assert.equal(events[0]?.kind, 'snapshot')
	assert.equal(service.detail({ sessionId: 's1', entityId: 'tool-1' }).result, rows[3]?.tool_result_content)
	followers[0]?.publish([...rows.slice(0, 3), { ...rows[3], tool_result_content: 'new result' }])
	assert.equal(events[1]?.kind, 'upsert')
	assert.equal(events[1]?.seq, 2)
	followers[0]?.publish(rows.slice(0, 1))
	assert.equal(events[2]?.kind, 'remove')
	const next = service.open({ sessionId: 's1' })
	assert.notEqual(next.generation, first.generation)
	assert(followers[0]?.signal.aborted)
	const before = events.length
	followers[0]?.publish(rows)
	assert.equal(events.length, before)
	await setImmediate()
	assert.equal(events.at(-1)?.seq, 1)
	service.close({ sessionId: 's1' })
	assert(followers[1]?.signal.aborted)
	assert.throws(() => service.detail({ sessionId: 's1', entityId: 'tool-1' }))
	service.closeAll()
})

test('normal sending while busy queues; only explicit interruption requests interrupt_and_send', async () => {
	const calls: Array<Parameters<SessionSource['send']>[0]> = []
	const service = createSessions(
		{
			follow: async () => {},
			send: async (input) => {
				calls.push(input)
				return { kind: input.intent === 'send' ? 'queued' : 'continued' }
			},
		},
		() => {},
		() => {},
	)
	const text = '  exact prompt\n\nwith trailing spaces  \n'
	assert.deepEqual(await service.sendPrompt({ sessionId: 's1', text, mode: 'normal' }), { outcome: 'queued' })
	assert.equal(calls[0]?.intent, 'send')
	assert.equal(calls[0]?.text, text)
	assert.match(calls[0]?.messageId ?? '', /^[a-f\d-]{36}$/)
	assert.deepEqual(await service.sendPrompt({ sessionId: 's1', text, mode: 'interrupt' }), { outcome: 'continued' })
	assert.equal(calls[1]?.intent, 'interrupt_and_send')
	await assert.rejects(service.sendPrompt({ sessionId: 's1', text, mode: 'queue' }))
	await assert.rejects(service.sendPrompt({ sessionId: 's1', text: '  ', mode: 'normal' }))
	assert.equal(calls.length, 2)
})

test('backend-accepted response loss is unknown and is never replayed; rejection stays distinct', async () => {
	let attempts = 0
	const service = createSessions(
		{
			follow: async () => {},
			send: async () => {
				attempts++
				if (attempts === 1) throw new Error('response lost after commit')
				return { kind: 'rejected' }
			},
		},
		() => {},
		() => {},
	)
	assert.deepEqual(await service.sendPrompt({ sessionId: 's1', text: 'keep me', mode: 'normal' }), {
		outcome: 'unknown',
	})
	await setImmediate()
	assert.equal(attempts, 1)
	assert.deepEqual(await service.sendPrompt({ sessionId: 's1', text: 'explicit retry', mode: 'normal' }), {
		outcome: 'rejected',
	})
})

test('production adapter scopes and paginates reads, aborts followers, and never retries mutations', async () => {
	const original = globalThis.fetch
	const requests: Array<{ url: string; body: Record<string, unknown> }> = []
	let reads = 0,
		writes = 0
	globalThis.fetch = (async (request: RequestInfo | URL, init?: RequestInit) => {
		const req = new Request(request, init)
		const body = JSON.parse(await req.text()) as Record<string, unknown>
		requests.push({ url: req.url, body })
		assert.equal(req.headers.get('Authorization'), 'Bearer test-token')
		if (req.url.endsWith('/sessions/events/list')) {
			reads++
			return Response.json({
				rows: reads === 1 ? Array.from({ length: 1000 }, (_, i) => ({ ...rows[0], id: `id-${i}` })) : [rows[1]],
			})
		}
		writes++
		throw new Error('accepted but disconnected')
	}) as typeof fetch
	try {
		const source = sessionSource(
			{ environment: 'local', apiOrigin: 'http://localhost:8700', syncOrigin: 'http://localhost:8888' },
			async () => 'test-token',
		)
		const controller = new AbortController()
		await assert.rejects(
			source.follow('session-id', controller.signal, (result) => {
				assert.equal(result.length, 1001)
				controller.abort()
			}),
		)
		assert.equal(reads, 2)
		assert.equal(requests[0]?.body.sessionId, 'session-id')
		assert.equal(requests[1]?.body.offset, 1000)
		await assert.rejects(
			source.send({ sessionId: 'session-id', text: 'hello', intent: 'send', messageId: 'm', eventId: 'e' }),
		)
		assert.equal(writes, 1)
	} finally {
		globalThis.fetch = original
	}
})
