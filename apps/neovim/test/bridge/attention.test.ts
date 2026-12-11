import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { test } from 'node:test'

import { overviewSource } from '../../bridge/src/adapters/overview.ts'
import type { Entity } from '../../bridge/src/protocol.ts'
import { projectRequests, requestEntities } from '../../bridge/src/services/attention.ts'

const sessions: Entity[] = [{ kind: 'session', id: 's1', taskId: 't1', name: 'Session', status: 'Idle', hostId: 'h1' }]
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
	const paths = new Set<string>()
	const controller = new AbortController()
	let attentionCount = 0
	globalThis.fetch = (async (input: RequestInfo | URL, init?: RequestInit) => {
		const request = new Request(input, init),
			path = new URL(request.url).pathname
		paths.add(path)
		assert.equal(request.headers.get('Authorization'), 'Bearer fake-token')
		if (path.endsWith('/projects/v2/list')) return Response.json({ projects: [] })
		const row =
			path === '/v2/tasks'
				? { id: 't1', name: 'Task', archived: 'false', is_draft: 'false', resource_owner_user_id: 'user' }
				: path === '/v2/sessions'
					? {
							id: 's1',
							task_id: 't1',
							title: 'Session',
							archived: 'false',
							status: 'ready_for_input',
							host_id: 'h1',
						}
					: {
							id: 'request-1',
							session_id: 's1',
							status: 'pending',
							tool_name: 'Bash',
							tool_input: { command: 'never execute' },
						}
		if (request.url.includes('offset=-1'))
			return new Response(
				JSON.stringify([
					{ key: row.id, value: row, headers: { operation: 'insert' } },
					{ headers: { control: 'up-to-date' } },
				]),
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
				},
			).follow(controller.signal, (entities) => {
				assert.equal(entities.filter((entity) => entity.kind === 'request').length, 1)
				controller.abort()
			}),
		)
		assert.deepEqual([...paths].sort(), [
			'/rpc/api/v1/projects/v2/list',
			'/v2/approvals',
			'/v2/sessions',
			'/v2/tasks',
		])
		assert.equal(attentionCount, 0, 'Aborted overview cannot resolve cached requests')
	} finally {
		controller.abort()
		globalThis.fetch = original
	}
})
