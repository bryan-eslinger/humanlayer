import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { test } from 'node:test'

import { approvalSource } from '../../bridge/src/adapters/approvals.ts'
import type { RequestDetail } from '../../bridge/src/services/attention.ts'
import { createRequests, type RequestSource } from '../../bridge/src/services/requests.ts'

const fixture = JSON.parse(
	await readFile(new URL('../fixtures/requests/pending.json', import.meta.url), 'utf8'),
) as RequestDetail
test('approve, deny, plan feedback, structured answers and fallback validate before dispatch', async () => {
	let current: RequestDetail | undefined = { ...fixture, requestKind: 'tool' }
	const calls: Parameters<RequestSource['resolve']>[] = []
	const source: RequestSource = {
		get: () => current,
		resolve: async (...args) => {
			calls.push(args)
			return 'resolved'
		},
	}
	const input = { requestId: fixture.id, revision: fixture.revision }
	assert.equal(createRequests(source).inspect(input), current)
	assert.deepEqual(await createRequests(source).respond({ ...input, action: 'approve' }), { outcome: 'resolved' })
	assert.deepEqual(await createRequests(source).respond({ ...input, action: 'deny', feedback: 'Do not run' }), {
		outcome: 'resolved',
	})
	current = { ...fixture, requestKind: 'plan' }
	await createRequests(source).respond({ ...input, action: 'deny', feedback: 'Keep planning\nAdd tests' })
	current = fixture
	const answers = [{ selections: ['Unit', 'Integration'], text: '' }]
	await createRequests(source).respond({ ...input, action: 'answer', answers })
	assert.deepEqual(calls.at(-1)?.[1].answers, answers)
	for (const answers of [
		[],
		[{ selections: ['unknown'], text: '' }],
		[{ selections: [], text: '' }],
		[{ selections: ['Unit', 'Unit'], text: '' }],
		[{ selections: ['Unit'], text: 'replacement must not supplement' }],
	]) {
		await assert.rejects(createRequests(source).respond({ ...input, action: 'answer', answers }))
	}
	current = { ...fixture, questions: [{ ...fixture.questions[0]!, multiSelect: false }] }
	await assert.rejects(createRequests(source).respond({ ...input, action: 'answer', answers }))
	current = { ...fixture, questions: [] }
	await createRequests(source).respond({ ...input, action: 'answer', feedback: 'Free-form answer\nwith details' })
	await assert.rejects(createRequests(source).respond({ ...input, action: 'approve' }))
	await assert.rejects(createRequests(source).respond({ ...input, action: 'deny' }))
	assert.equal(calls.length, 5)
	assert.throws(() => createRequests(source).inspect({ ...input, revision: 'obsolete' }))
	current = undefined
	await assert.rejects(createRequests(source).respond({ ...input, action: 'deny' }))
	assert.equal(calls.length, 5)
})

test('duplicate, rejected, and uncertain responses do not silently replay a mutation', async () => {
	let writes = 0,
		finish: ((value: 'resolved' | 'rejected') => void) | undefined
	const source: RequestSource = {
		get: () => ({ ...fixture, requestKind: 'tool' }),
		resolve: async () => {
			writes++
			return new Promise((resolve) => {
				finish = resolve
			})
		},
	}
	const service = createRequests(source),
		input = { requestId: fixture.id, revision: fixture.revision, action: 'approve' }
	const pending = service.respond(input)
	assert.deepEqual(await service.respond(input), { outcome: 'pending' })
	assert.equal(writes, 1)
	finish!('resolved')
	await pending
	assert.deepEqual(await service.respond(input), { outcome: 'resolved' })
	const rejected = createRequests({ ...source, resolve: async () => 'rejected' })
	assert.deepEqual(await rejected.respond(input), { outcome: 'rejected' })
	assert.deepEqual(await rejected.respond(input), { outcome: 'rejected' })
	const unknown = createRequests({
		...source,
		resolve: async () => {
			writes++
			throw new Error('committed, response lost')
		},
	})
	assert.deepEqual(await unknown.respond(input), { outcome: 'unknown' })
	assert.deepEqual(await unknown.respond(input), { outcome: 'unknown' })
	assert.equal(writes, 2)
})

test('production adapter translates questions to denial feedback, never applies suggestions, never retries', async () => {
	const original = globalThis.fetch
	const payloads: Record<string, unknown>[] = []
	let mode = 'success'
	globalThis.fetch = (async (input: RequestInfo | URL, init?: RequestInit) => {
		const request = new Request(input, init)
		assert.equal(request.headers.get('Authorization'), 'Bearer fake-token')
		assert.match(request.url, /\/approvals\/resolve$/)
		payloads.push(JSON.parse(await request.text()))
		if (mode === 'lost') throw new Error('response lost')
		if (mode === 'rejected')
			return Response.json(
				{ defined: false, code: 'FORBIDDEN', status: 403, message: 'Forbidden' },
				{ status: 403 },
			)
		return Response.json({ success: true, transactionId: 'tx' })
	}) as typeof fetch
	try {
		const source = approvalSource(
			{ environment: 'local', apiOrigin: 'http://localhost:8700', syncOrigin: 'http://localhost:8888' },
			async () => 'fake-token',
			() => fixture,
		)
		await source.resolve(fixture, { action: 'answer', answers: [{ selections: ['Unit'], text: 'Other checks' }] })
		assert.deepEqual(payloads[0], {
			approvalId: fixture.id,
			decision: 'deny',
			comment: 'The user answered your questions:\n\nWhich checks?\n\u2192 Unit, Other checks',
		})
		await source.resolve(fixture, { action: 'approve' })
		assert.deepEqual(payloads[1], { approvalId: fixture.id, decision: 'approve' })
		mode = 'rejected'
		assert.equal(await source.resolve(fixture, { action: 'deny', feedback: 'Stop' }), 'rejected')
		mode = 'lost'
		await assert.rejects(source.resolve(fixture, { action: 'deny' }))
		assert.equal(payloads.length, 4)
	} finally {
		globalThis.fetch = original
	}
})

test('inspection never authorizes a replacement or another-client-resolved request', async () => {
	let current: RequestDetail | undefined = { ...fixture, requestKind: 'plan' }
	let writes = 0
	const service = createRequests({
		get: () => current,
		resolve: async () => {
			writes++
			return 'resolved'
		},
	})
	const input = { requestId: fixture.id, revision: fixture.revision, action: 'deny', feedback: '' }
	service.inspect(input)
	current = { ...current, revision: 'replacement' }
	await assert.rejects(service.respond(input), { code: -32004 })
	current = undefined
	await assert.rejects(service.respond(input), { code: -32004 })
	assert.equal(writes, 0)
	current = { ...fixture, requestKind: 'plan' }
	assert.deepEqual(await service.respond(input), { outcome: 'resolved' })
	assert.equal(writes, 1, 'Keep planning permits empty optional feedback')
})
