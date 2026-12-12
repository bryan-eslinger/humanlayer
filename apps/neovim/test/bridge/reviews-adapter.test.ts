import assert from 'node:assert/strict'
import test from 'node:test'

import { reviewSource } from '../../bridge/src/adapters/diff-comments.ts'

test('production review adapter scopes and paginates comments, validates recipient permissions, and dispatches mutations once', async () => {
	const original = globalThis.fetch
	const calls: { path: string; body: Record<string, unknown> }[] = []
	let pages = 0
	globalThis.fetch = (async (request: RequestInfo | URL, init?: RequestInit) => {
		const req = new Request(request, init),
			path = new URL(req.url).pathname
		const body = JSON.parse(await req.text()) as Record<string, unknown>
		assert.equal(req.headers.get('Authorization'), 'Bearer review-token')
		calls.push({ path, body })
		if (path.endsWith('/sync/v2/diffComments')) {
			pages++
			return Response.json({
				rows:
					pages === 1
						? Array.from({ length: 1000 }, (_, id) => ({
								id: String(id),
								task_id: 'task',
								created_at: '2',
								updated_at: '3',
							}))
						: [
								{ id: 'last', task_id: 'task', created_at: '10', updated_at: '11' },
								{ id: 'wrong-task', task_id: 'other' },
							],
			})
		}
		if (path.endsWith('/sync/tasks'))
			return Response.json({ rows: [{ id: 'task', archived: false, resource_owner_user_id: 'user' }] })
		if (path.endsWith('/sync/sessions'))
			return Response.json({
				rows: [
					{
						id: 'eligible',
						task_id: 'task',
						created_by: 'user',
						status: 'running',
						archived: false,
						summary: 'Busy',
						created_at: 1,
						updated_at: 5,
						last_activity_at: 10,
						multiplayer_prompting_user_ids: [],
						multiplayer_prompting_started_at: null,
						multiplayer_prompting_expires_at: null,
					},
					{
						id: 'other-creator',
						task_id: 'task',
						created_by: 'other',
						status: 'running',
						archived: false,
						summary: 'Not promptable',
						created_at: 1,
						updated_at: 20,
						last_activity_at: 30,
						multiplayer_prompting_user_ids: [],
						multiplayer_prompting_started_at: null,
						multiplayer_prompting_expires_at: null,
					},
				],
			})
		throw new Error('Accepted but response lost')
	}) as typeof fetch
	try {
		const source = reviewSource(
			{ environment: 'local', apiOrigin: 'http://localhost:8700', syncOrigin: 'http://localhost:8888' },
			async () => 'review-token',
			'user',
		)
		assert.equal((await source.list('task')).length, 1001)
		assert.equal(calls[1].body.offset, 1000)
		assert.deepEqual(calls[0].body.where, { type: 'comparison', field: ['task_id'], operator: 'eq', value: 'task' })
		const recipients = await source.recipients('task')
		assert.equal(recipients.find((row) => row.id === 'eligible')?.eligible, true)
		assert.equal(recipients.find((row) => row.id === 'other-creator')?.eligible, false)
		const anchor = {
			v: 1 as const,
			repoId: 'repo',
			path: 'code.lua',
			patchHash: 'version',
			start: { side: 'old' as const, line: 1 },
			end: { side: 'old' as const, line: 2 },
			selectedDiff: '-one\n-two',
		}
		await assert.rejects(source.create({ id: 'comment', taskId: 'task', contentText: 'exact', anchor }))
		await assert.rejects(
			source.reply({ id: 'reply', taskId: 'task', rootCommentId: 'comment', contentText: 'reply' }),
		)
		await assert.rejects(source.resolve({ commentId: 'comment', isResolved: false }))
		await assert.rejects(
			source.send({
				sessionId: 'eligible',
				text: 'exact exported text',
				intent: 'send',
				messageId: 'message',
				eventId: 'event',
			}),
		)
		const mutations = calls.filter((call) => !call.path.includes('/sync/'))
		assert.deepEqual(
			mutations.map((call) => call.path.split('/').slice(-2).join('/')),
			['diffComments/create', 'diffComments/reply', 'diffComments/resolve', 'v2/continue'],
		)
		assert.deepEqual(mutations[0].body, { id: 'comment', taskId: 'task', contentText: 'exact', anchor })
		assert.equal(mutations[3].body.intent, 'send')
	} finally {
		globalThis.fetch = original
	}
})
