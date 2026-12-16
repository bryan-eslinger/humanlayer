import assert from 'node:assert/strict'
import { test } from 'node:test'

import { taskSource } from '../../bridge/src/adapters/tasks.ts'
import { createTasks } from '../../bridge/src/services/tasks.ts'
import { config, taskFixture } from './task-fixture.ts'

test('rename/archive/unarchive require ownership and explicit session cascade, interruption requires own active session', async () => {
	const source = taskFixture(),
		calls: unknown[] = []
	source.rename = async (input) => {
		calls.push(input)
		return { success: true }
	}
	source.archive = async (input) => {
		calls.push(input)
		return { success: true }
	}
	source.interrupt = async (input) => {
		calls.push(input)
		return { success: true }
	}
	source.archived = async () => [
		{ id: 'task', name: 'Archived', owner: 'user', archived: true },
		{ id: 'other', name: 'Other', owner: 'other', archived: true },
	]
	const service = createTasks(source, () => 'user')
	source.managementSessions = async () => [
		{ id: 'active', taskId: 'task', creator: 'user', status: 'running', archived: false, name: 'Active' },
	]
	assert.deepEqual((await service.archiveImpact({ taskId: 'task' })).sessions, [
		{ id: 'active', name: 'Active', status: 'running', archived: false },
	])
	await assert.rejects(createTasks(source, () => 'another').archiveImpact({ taskId: 'task' }))
	assert.equal((await service.rename({ taskId: 'task', name: 'Renamed' })).outcome, 'applied')
	for (const archived of [true, false])
		for (const cascadeToSessions of [true, false]) {
			const result = await service.archive({ taskId: 'task', archived, cascadeToSessions, confirmed: true })
			assert.equal(result.outcome, 'applied')
			assert.equal(result.invalidateDiff, archived)
		}
	assert.equal((await service.interrupt({ sessionId: 'session', confirmed: true })).outcome, 'applied')
	assert.deepEqual(calls.at(-1), { sessionId: 'session' }, 'Interruption does not send a prompt')
	assert.deepEqual(await service.archived(), [{ id: 'task', name: 'Archived' }])
	await assert.rejects(service.archive({ taskId: 'task', archived: true, confirmed: true }))
	await assert.rejects(service.archive({ taskId: 'task', archived: true, cascadeToSessions: true }))
	await assert.rejects(service.rename({ taskId: 'task', name: '  ' }))
	await assert.rejects(createTasks(source, () => 'another').rename({ taskId: 'task', name: 'No' }))
	await assert.rejects(
		createTasks(source, () => 'another').archive({
			taskId: 'task',
			archived: true,
			cascadeToSessions: true,
			confirmed: true,
		}),
	)
	await assert.rejects(createTasks(source, () => 'another').interrupt({ sessionId: 'session', confirmed: true }))
	source.session = async (id) => ({ id, taskId: 'task', creator: 'user', status: 'ready_for_input', archived: false })
	await assert.rejects(service.interrupt({ sessionId: 'session', confirmed: true }))
	assert.equal(calls.length, 6)
})

test('management rejection and uncertain outcomes are distinct', async () => {
	const source = taskFixture(),
		service = createTasks(source, () => 'user')
	source.rename = async () => {
		throw Object.assign(new Error('forbidden'), { status: 403 })
	}
	assert.equal((await service.rename({ taskId: 'task', name: 'New' })).outcome, 'rejected')
	source.archive = async () => {
		throw new Error('lost')
	}
	const result = await service.archive({ taskId: 'task', archived: true, cascadeToSessions: false, confirmed: true })
	assert.equal(result.outcome, 'unknown')
	assert.equal(result.invalidateDiff, true)
})

test('production task adapter scopes reads, preserves cascade choice, and never retries writes', async () => {
	const original = globalThis.fetch,
		calls: { path: string; body: Record<string, unknown> }[] = []
	globalThis.fetch = (async (input: RequestInfo | URL, init?: RequestInit) => {
		const request = new Request(input, init),
			path = new URL(request.url).pathname,
			body = JSON.parse(await request.text())
		assert.equal(request.headers.get('Authorization'), 'Bearer token')
		calls.push({ path, body })
		if (path.endsWith('/sync/tasks'))
			return Response.json({
				rows: [{ id: 'task', name: 'Task', resource_owner_user_id: 'user', archived: true }],
			})
		if (path.endsWith('/sync/sessions'))
			return Response.json({
				rows: [{ id: 'session', task_id: 'task', created_by: 'user', status: 'running', archived: false }],
			})
		throw new Error('Response lost')
	}) as typeof fetch
	try {
		const source = taskSource(config, async () => 'token', 'user')
		assert.equal((await source.task('task'))?.owner, 'user')
		assert.equal((await source.session('session'))?.creator, 'user')
		assert.equal((await source.archived()).length, 1)
		await assert.rejects(source.rename({ taskId: 'task', name: 'New' }))
		await assert.rejects(source.archive({ taskId: 'task', archived: true, cascadeToSessions: false }))
		await assert.rejects(source.interrupt({ sessionId: 'session' }))
		assert.equal(calls.length, 6)
		assert.deepEqual(calls[0]?.body.where, { type: 'comparison', field: ['id'], operator: 'eq', value: 'task' })
		assert.deepEqual(calls[4]?.body, { taskId: 'task', archived: true, cascadeToSessions: false })
		assert.deepEqual(calls[5]?.body, { sessionId: 'session' })
	} finally {
		globalThis.fetch = original
	}
})
