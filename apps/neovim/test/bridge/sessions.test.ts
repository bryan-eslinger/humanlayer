import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { test } from 'node:test'
import { setImmediate } from 'node:timers/promises'

import { projectConversation, type ConversationRow } from '../../bridge/src/adapters/conversation.ts'
import { sessionSource } from '../../bridge/src/adapters/sessions.ts'
import { conversationTransfer, CONVERSATION_FRAME_LIMIT } from '../../bridge/src/services/conversation-transfer.ts'
import { createSessions, type SessionEvent, type SessionSource } from '../../bridge/src/services/sessions.ts'
import { frame, MAX_FRAME } from '../../bridge/src/transport.ts'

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

test('semantic events preserve complete source text, ancestry, roles, and unmatched results', async () => {
	const fixture = JSON.parse(
		await readFile(new URL('../fixtures/protocol/conversation.json', import.meta.url), 'utf8'),
	)
	const projection = projectConversation(rows)
	assert.deepEqual(projection.slice(0, 3), fixture.entities.slice(0, 3))
	assert.equal(projection[3]?.kind, 'toolResult')
	assert.equal(projection[3] && 'text' in projection[3] && projection[3].text, rows[3]?.tool_result_content)
	const unmatched = projectConversation([
		{
			id: 'orphan',
			event_type: 'tool_result',
			tool_result_content: '',
			content: 'not a fallback',
			parent_tool_use_id: 'parent',
		},
	])
	assert.deepEqual(unmatched[0], {
		id: 'orphan',
		order: 0,
		state: 'persisted',
		parentToolUseId: 'parent',
		kind: 'toolResult',
		toolUseId: null,
		text: '',
	})
	assert.equal(
		projectConversation([{ id: 'call', event_type: 'tool_call', tool_input_json: { text: 'nested' } }])[0]?.kind,
		'toolCall',
	)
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
	assert.equal(events[0]?.kind, 'begin')
	assert.equal(events.at(-1)?.kind, 'commit')
	const count = events.length
	followers[0]?.publish([...rows.slice(0, 3), { ...rows[3], tool_result_content: 'new result' }])
	assert.equal(events[count]?.kind, 'begin')
	assert.equal(events[count]?.seq, count + 1)
	followers[0]?.publish(rows.slice(0, 1))
	assert.equal(events.at(-1)?.kind, 'commit')
	for (const [index, event] of events.entries()) assert.equal(event.seq, index + 1)
	const next = service.open({ sessionId: 's1' })
	assert.notEqual(next.generation, first.generation)
	assert(followers[0]?.signal.aborted)
	const before = events.length
	followers[0]?.publish(rows)
	assert.equal(events.length, before)
	await setImmediate()
	assert.equal(events[before]?.seq, 1)
	service.close({ sessionId: 's1' })
	assert(followers[1]?.signal.aborted)
	service.closeAll()
})

test('oversized semantic bodies cross bounded frames with exact UTF-8 round trips', () => {
	const text = '\u{1f600}\u00e9\\\n```\n# literal\n'.repeat(900000)
	const events = projectConversation([{ id: 'huge', event_type: 'tool_result', tool_result_content: text }])
	assert(Buffer.byteLength(JSON.stringify(events)) > MAX_FRAME)
	const parts = [...conversationTransfer(events)]
	let content = '',
		offset = 0
	for (const part of parts) {
		assert(
			frame({
				jsonrpc: '2.0',
				method: 'session.event',
				params: { sessionId: 's', subscriptionId: 'subscription', generation: 'generation', seq: 1, ...part },
			}).length < CONVERSATION_FRAME_LIMIT,
		)
		if (part.kind === 'chunk') {
			assert.equal(part.offset, offset)
			assert(!part.data.includes('\ufffd'))
			content += part.data
			offset += Buffer.byteLength(part.data)
		}
	}
	assert.deepEqual(JSON.parse(content), events[0])
	assert.equal(parts[0]?.kind, 'begin')
	assert.equal(parts.at(-1)?.kind, 'commit')
	assert.throws(() => frame({ text }), /limit/)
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

test('only authoritative client rejections are rejected; timeout and server failures stay unknown without replay', async () => {
	for (const status of [400, 401, 402, 403, 404, 409, 422, 408, 429, 500, 503]) {
		let calls = 0
		const service = createSessions(
			{
				follow: async () => {},
				send: async () => {
					calls++
					throw { status }
				},
			},
			() => {},
			() => {},
		)
		assert.deepEqual(await service.sendPrompt({ sessionId: 's1', text: 'retain this text', mode: 'normal' }), {
			outcome: [400, 401, 402, 403, 404, 409, 422].includes(status) ? 'rejected' : 'unknown',
		})
		await setImmediate()
		assert.equal(calls, 1)
	}
})
