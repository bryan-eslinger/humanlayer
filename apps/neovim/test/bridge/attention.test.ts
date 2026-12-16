import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { test } from 'node:test'

import { normalize, overviewSource } from '../../bridge/src/adapters/overview.ts'
import { Shape } from '../../bridge/src/adapters/shapes.ts'
import type { Entity } from '../../bridge/src/protocol.ts'
import { projectRequests, requestEntities, type RequestDetail } from '../../bridge/src/services/attention.ts'

const sessions: Entity[] = [{ kind: 'session', id: 's1', taskId: 't1', name: 'Session', status: 'Idle', hostId: 'h1' }]
const wireSessionId = '0193eeba-0000-7000-8000-000000000010'
const wireTaskId = '0193eeba-0000-7000-8000-000000000040'
const wireFixture = new URL('../fixtures/requests/electric.json', import.meta.url)

test('failure and stalled destinations stay distinct from requests; summaries retain only inspected identity', () => {
	const entities: Entity[] = [
		{ kind: 'session', id: 'failed', taskId: 't1', name: 'Failed session', status: 'Failed', hostId: 'h1' },
		{ kind: 'session', id: 'stalled', taskId: 't1', name: 'Stalled session', status: 'Stalled', hostId: 'h1' },
	]
	assert.deepEqual(projectRequests([], entities), [], 'Failure/stall attention must not invent an approval')
	const requests = projectRequests(
		[
			{ id: 'a', session_id: 'failed', status: 'pending', tool_name: 'Read', tool_input: { path: 'first' } },
			{
				id: 'b',
				session_id: 'stalled',
				status: 'pending',
				tool_name: 'ExitPlanMode',
				tool_input: { plan: 'second' },
			},
		],
		entities,
	)
	assert.deepEqual(
		requestEntities(requests).map((request) => {
			assert.equal(request.kind, 'request')
			if (request.kind !== 'request') throw new Error('Expected a request summary')
			return [request.id, request.sessionId, request.taskId]
		}),
		[
			['a', 'failed', 't1'],
			['b', 'stalled', 't1'],
		],
	)
	assert(requestEntities(requests).every((request) => !('details' in request) && !('questions' in request)))
})

test('Electric JSONB inputs decode once while malformed and scalar inputs remain inspectable', async () => {
	const messages = JSON.parse(await readFile(wireFixture, 'utf8'))
	const entities: Entity[] = [{ ...sessions[0]!, id: wireSessionId }]
	const requests = projectRequests(
		messages
			.filter((message: { value?: unknown }) => message.value)
			.map((message: { value: Record<string, unknown> }) => message.value),
		entities,
	)
	assert.equal(requests.length, 2, 'Raw wire inputs do not suppress pending request summaries')
	assert.deepEqual(requests[0]?.questions, [
		{ question: 'Which checks?', multiSelect: false, options: [{ label: 'Unit', description: 'Run unit tests' }] },
	])
	assert.equal(requests[1]?.details, 'Build safely\n\nRun tests first.')
	const row = messages[0].value
	for (const input of [
		null,
		[],
		123,
		'invalid JSON',
		'null',
		'[]',
		'123',
		'"text"',
		JSON.stringify(row.tool_input),
	]) {
		const request = projectRequests([{ ...row, tool_input: input }], entities)[0]!
		assert.deepEqual(request.questions, [])
		assert.equal(typeof request.details, 'string')
	}
	assert.deepEqual(
		projectRequests([{ ...row, tool_input: JSON.parse(row.tool_input) }], entities)[0]?.questions,
		requests[0]?.questions,
	)
})

test('raw Electric snapshot, partial updates, deletion and rotation preserve request joins and status filtering', async () => {
	const original = globalThis.fetch
	const messages = JSON.parse(await readFile(wireFixture, 'utf8'))
	const [question, plan] = messages
	const batches = [
		Response.json(messages, { headers: { 'electric-offset': '1_0', 'electric-handle': 'first' } }),
		Response.json([
			{
				key: question.key,
				value: { tool_input: '{"questions":[]}', updated_at: '1797033600002' },
				headers: { operation: 'update' },
			},
		]),
		Response.json([
			{ key: question.key, value: { status: 'approved' }, headers: { operation: 'update' } },
			{ key: plan.key, value: { status: 'denied' }, headers: { operation: 'update' } },
		]),
		Response.json([
			{ key: question.key, value: { status: 'pending' }, headers: { operation: 'update' } },
			{ key: plan.key, headers: { operation: 'delete' } },
		]),
		new Response(null, { status: 409, headers: { 'electric-handle': 'rotated' } }),
		Response.json([{ headers: { control: 'up-to-date' } }]),
	]
	let poll = 0
	globalThis.fetch = (async (input: RequestInfo | URL, init?: RequestInit) => {
		const request = new Request(input, init)
		const url = new URL(request.url)
		assert.equal(url.pathname, '/v2/approvals')
		assert.equal(request.headers.get('Authorization'), 'Bearer fake-token')
		if (poll === 1) {
			assert.equal(url.searchParams.get('live'), 'true')
			assert.equal(url.searchParams.get('handle'), 'first')
			assert.equal(url.searchParams.get('offset'), '1_0')
		}
		if (poll === 5) {
			assert.equal(url.searchParams.get('offset'), '-1')
			assert.equal(url.searchParams.get('handle'), 'rotated')
			assert.equal(url.searchParams.has('live'), false)
		}
		return batches[poll++]!
	}) as typeof fetch
	try {
		const shape = new Shape('http://localhost:8888/v2/approvals')
		const entities = normalize(
			[],
			[{ id: wireTaskId, name: 'Task', archived: 'false', is_draft: 'false', resource_owner_user_id: 'user' }],
			[
				{
					id: wireSessionId,
					task_id: wireTaskId,
					title: 'Session',
					archived: 'false',
					status: 'needs_approval',
					host_id: 'h1',
				},
			],
			'user',
		)
		const requests = () => projectRequests(shape.current(), entities)
		await shape.poll('fake-token', new AbortController().signal)
		assert.equal(shape.ready, true)
		assert.equal(requests().length, 2)
		assert(
			requests().every((request) => request.sessionId === wireSessionId && request.taskId === wireTaskId),
			'Join uses session identity, not nullable or incorrect approval task IDs',
		)
		assert.equal(
			projectRequests(shape.current(), []).length,
			0,
			'Ineligible sessions cannot gain visibility from approvals',
		)
		const revision = requests()[0]!.revision
		await shape.poll('fake-token', new AbortController().signal)
		assert.equal(requests().length, 2)
		assert.notEqual(requests()[0]!.revision, revision)
		assert.deepEqual(requests()[0]!.questions, [])
		await shape.poll('fake-token', new AbortController().signal)
		assert.equal(requests().length, 0)
		await shape.poll('fake-token', new AbortController().signal)
		assert.equal(requests().length, 1)
		await shape.poll('fake-token', new AbortController().signal)
		assert.equal(shape.ready, false)
		assert.equal(requests().length, 0)
		await shape.poll('fake-token', new AbortController().signal)
		assert.equal(shape.ready, true)
		assert.equal(requests().length, 0, 'Rotated snapshots do not resurrect removed requests')
	} finally {
		globalThis.fetch = original
	}
})
test('requests follow eligible source sessions and validate unknown tool inputs conservatively', async () => {
	const fixture = JSON.parse(await readFile(new URL('../fixtures/requests/pending.json', import.meta.url), 'utf8'))
	const row = {
		id: 'request-1',
		session_id: 's1',
		task_id: 'incorrect-task',
		status: 'pending',
		tool_name: 'Ask_User_Question',
		tool_input: { questions: fixture.questions },
	}
	const request = projectRequests([row], sessions)[0]!
	assert.deepEqual(request.questions, fixture.questions)
	assert.equal(request.taskId, 't1')
	assert.equal(request.name, fixture.name)
	assert.equal(request.requestKind, fixture.requestKind)
	assert.equal(
		projectRequests(
			[
				{ ...row, status: 'denied' },
				{ ...row, session_id: 'unrelated' },
			],
			sessions,
		).length,
		0,
	)
	for (const input of [
		null,
		'untyped',
		[],
		{ questions: [{ question: 'Bad options', options: [null] }] },
		{ questions: [{ question: 'Bad multi', options: [], multiSelect: 'false' }] },
	]) {
		const fallback = projectRequests([{ ...row, tool_input: input }], sessions)[0]!
		assert.deepEqual(fallback.questions, [])
		assert.equal(typeof fallback.details, 'string')
	}
	assert.equal(
		projectRequests([{ ...row, tool_name: 'Exit_Plan_Mode', tool_input: { plan: 'Build safely' } }], sessions)[0]
			?.details,
		'Build safely',
	)
	assert.equal(projectRequests([{ ...row, tool_name: 'UnfamiliarTool' }], sessions)[0]?.requestKind, 'tool')
	assert.equal(projectRequests([], sessions).length, 0, 'Idle status alone is not a request')
	assert.notEqual(projectRequests([{ ...row, tool_input: {} }], sessions)[0]?.revision, request.revision)
	const summary = requestEntities([request])[0]!
	assert(!('details' in summary) && !('questions' in summary), 'Global overview never publishes request bodies')
})

test('production overview follows only summaries and approvals, never global conversation detail', async () => {
	const original = globalThis.fetch
	const approvals = JSON.parse(await readFile(wireFixture, 'utf8'))
	const paths = new Set<string>()
	const controller = new AbortController()
	let attentionCount = 0
	let published: Entity[] = []
	let details: RequestDetail[] = []
	globalThis.fetch = (async (input: RequestInfo | URL, init?: RequestInit) => {
		const request = new Request(input, init),
			path = new URL(request.url).pathname
		paths.add(path)
		assert.equal(request.headers.get('Authorization'), 'Bearer fake-token')
		if (path.endsWith('/projects/v2/list')) return Response.json({ projects: [] })
		const row =
			path === '/v2/tasks'
				? { id: wireTaskId, name: 'Task', archived: 'false', is_draft: 'false', resource_owner_user_id: 'user' }
				: path === '/v2/sessions'
					? {
							id: wireSessionId,
							task_id: wireTaskId,
							title: 'Session',
							archived: 'false',
							status: 'needs_approval',
							host_id: 'h1',
						}
					: { id: 'queued', session_id: wireSessionId, status: 'pending' }
		if (request.url.includes('offset=-1'))
			return new Response(
				JSON.stringify(
					path === '/v2/approvals'
						? approvals
						: [
								{ key: row?.id, value: row, headers: { operation: 'insert' } },
								{ headers: { control: 'up-to-date' } },
							],
				),
				{ headers: { 'electric-offset': '1_0', 'electric-handle': 'fake-handle' } },
			)
		return new Promise<Response>((_, reject) => {
			const signal = request.signal
			if (signal.aborted) reject(new Error('aborted'))
			else signal.addEventListener('abort', () => reject(new Error('aborted')), { once: true })
		})
	}) as typeof fetch
	try {
		await assert.rejects(
			overviewSource(
				{ environment: 'local', apiOrigin: 'http://localhost:8700', syncOrigin: 'http://localhost:8888' },
				async () => 'fake-token',
				'user',
				(requests) => {
					attentionCount = requests.length
					if (requests.length) details = requests
				},
			).follow(controller.signal, (entities) => {
				published = entities
				if (entities.some((entity) => entity.kind === 'session' && entity.queuedCount === 1)) controller.abort()
			}),
		)
		assert.equal(published.filter((entity) => entity.kind === 'request').length, 2)
		assert(published.some((entity) => entity.kind === 'session' && entity.queuedCount === 1))
		assert.equal(details[0]?.questions[0]?.question, 'Which checks?')
		assert.equal(details[1]?.details, 'Build safely\n\nRun tests first.')
		assert.deepEqual([...paths].sort(), [
			'/rpc/api/v1/projects/v2/list',
			'/v2/approvals',
			'/v2/queued-messages/metadata',
			'/v2/sessions',
			'/v2/tasks',
		])
		assert.equal(attentionCount, 0, 'Aborted overview cannot resolve cached requests')
	} finally {
		controller.abort()
		globalThis.fetch = original
	}
})
