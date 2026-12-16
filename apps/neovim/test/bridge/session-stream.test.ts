import assert from 'node:assert/strict'
import { test } from 'node:test'
import { setTimeout as delay } from 'node:timers/promises'

import { sessionStream } from '../../bridge/src/adapters/session-stream.ts'

test('production live reader hydrates with auth, replays before SSE, validates records, and cancels', async () => {
	const original = globalThis.fetch
	const sessionId = '00000000-0000-4000-8000-000000000001'
	const eventId = '00000000-0000-4000-8000-000000000002'
	const start = {
		id: '00000000-0000-4000-8000-000000000003',
		type: 'text_block_start',
		session_id: sessionId,
		message_seq: 1,
		timestamp: 1,
		block_seq: 0,
		conversation_event_id: eventId,
	}
	const delta = {
		...start,
		id: '00000000-0000-4000-8000-000000000004',
		type: 'text_delta',
		delta_seq: 0,
		content: 'live token',
	}
	const change = (event: typeof start | typeof delta) => ({
		type: event.type,
		key: event.id,
		value: event,
		headers: { operation: 'insert' },
	})
	const controller = new AbortController()
	const calls: string[] = [],
		received: string[] = []
	let ready = false
	globalThis.fetch = (async (input: RequestInfo | URL, init?: RequestInit) => {
		const req = new Request(input, init),
			url = new URL(req.url)
		assert.equal(req.headers.get('Authorization'), 'Bearer test-token')
		calls.push(url.pathname)
		if (url.pathname.endsWith('/getOrHydrate')) {
			assert.deepEqual(JSON.parse(await req.text()), { sessionIds: [sessionId] })
			return Response.json({ streams: [] })
		}
		assert.equal(url.pathname, `/streams/sessions/${sessionId}`)
		if (!url.searchParams.has('live')) {
			assert.equal(url.searchParams.get('offset'), '-1')
			return Response.json([change(start)], {
				headers: { 'Stream-Next-Offset': '1', 'Stream-Up-To-Date': 'true' },
			})
		}
		assert.equal(url.searchParams.get('live'), 'sse')
		assert.equal(url.searchParams.get('offset'), '1')
		return new Response(
			new ReadableStream({
				start(body) {
					body.enqueue(new TextEncoder().encode(`event: data\ndata: ${JSON.stringify([change(delta)])}\n\n`))
					body.enqueue(
						new TextEncoder().encode('event: control\ndata: {"streamNextOffset":"2","upToDate":true}\n\n'),
					)
					req.signal.addEventListener('abort', () => body.close(), { once: true })
				},
			}),
			{ headers: { 'Content-Type': 'text/event-stream' } },
		)
	}) as typeof fetch
	try {
		const running = sessionStream(
			{ environment: 'local', apiOrigin: 'http://localhost:8700', syncOrigin: 'http://localhost:8888' },
			async () => 'test-token',
		)(
			sessionId,
			controller.signal,
			(event) => {
				received.push(event.type)
			},
			() => {
				ready = true
			},
		)
		for (let attempt = 0; attempt < 100 && received.length < 2; attempt++) await delay(10)
		assert(ready)
		assert.deepEqual(received, ['text_block_start', 'text_delta'])
		controller.abort()
		await running.catch((error) => {
			assert(controller.signal.aborted, String(error))
		})
		assert(calls[0]?.endsWith('/getOrHydrate'))
		const completed = calls.length
		assert(completed >= 3)
		await delay(30)
		assert.equal(calls.length, completed, 'Cancellation must stop new stream requests')
	} finally {
		controller.abort()
		globalThis.fetch = original
	}
})
