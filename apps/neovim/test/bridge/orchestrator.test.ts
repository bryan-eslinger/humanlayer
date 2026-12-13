import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import test from 'node:test'

import { orchestratorSource } from '../../bridge/src/adapters/orchestrator.ts'
import { createOrchestrator, type OrchestratorSource } from '../../bridge/src/services/orchestrator.ts'

function fixture(): OrchestratorSource {
	return {
		project: async (id) => ({ id, name: 'Renamed project', archived: false }),
		session: async (id) => ({ id, taskId: 'task', archived: false }),
		task: async (id) => ({ id, projectId: 'project', archived: false }),
		recipients: async (taskId) => [
			{
				id: 'session',
				taskId,
				name: 'Renamed session on another host',
				eligible: true,
				activity: 1,
				status: 'running',
			},
		],
	}
}
test('orchestrator validates exact identities and returns starter instructions without mutation', async () => {
	const starter = await readFile(new URL('../../bridge/prompts/project-orchestrator.md', import.meta.url), 'utf8')
	const service = createOrchestrator(fixture(), starter)
	const input = { projectId: 'project', sessionId: 'session' }
	assert.equal((await service.validate(input)).sessionId, 'session')
	assert.equal((await service.instructions(input)).text, starter)
	assert.match(starter, /not durable backend dependency gates/)
	assert.match(starter, /do not create workers until the user authorizes/)
})
test('orchestrator rejects missing, archived, mismatched, and unauthorized associations', async () => {
	const input = { projectId: 'project', sessionId: 'session' }
	for (const change of [
		{ project: async () => ({ id: 'project', name: 'Project', archived: true }) },
		{ project: async () => ({ id: 'other', name: 'Project', archived: false }) },
		{ session: async () => undefined },
		{ session: async () => ({ id: 'session', taskId: 'task', archived: true }) },
		{ session: async () => ({ id: 'other', taskId: 'task', archived: false }) },
		{ session: async () => ({ id: 'session', taskId: null, archived: false }) },
		{ task: async () => undefined },
		{ task: async () => ({ id: 'task', projectId: 'project', archived: true }) },
		{ task: async () => ({ id: 'task', projectId: 'other', archived: false }) },
		{ recipients: async () => [] },
	] satisfies Partial<OrchestratorSource>[]) {
		await assert.rejects(createOrchestrator({ ...fixture(), ...change }, 'starter').validate(input))
	}
	await assert.rejects(createOrchestrator(fixture(), '').validate({ projectId: '', sessionId: 'session' }))
})

test('production orchestrator uses authenticated scoped reads and existing prompting rules, never mutations', async () => {
	const original = globalThis.fetch
	const calls: { path: string; body: Record<string, unknown> }[] = []
	let status = 'running',
		projectId = 'project',
		owner = 'user'
	const session = () => ({
		id: 'session',
		task_id: 'task',
		archived: false,
		created_by: 'user',
		status,
		created_at: 1,
		updated_at: 2,
		last_activity_at: 3,
		multiplayer_prompting_user_ids: [],
	})
	globalThis.fetch = (async (request: RequestInfo | URL, init?: RequestInit) => {
		const req = new Request(request, init),
			path = new URL(req.url).pathname,
			body = JSON.parse(await req.text()) as Record<string, unknown>
		assert.equal(req.headers.get('Authorization'), 'Bearer test-orchestrator-token')
		calls.push({ path, body })
		if (path.endsWith('/projects/v2/get'))
			return Response.json({ project: { id: 'project', name: 'Renamed project', archived: false } })
		if (path.endsWith('/sync/sessions')) return Response.json({ rows: [session()] })
		if (path.endsWith('/sync/tasks'))
			return Response.json({
				rows: [{ id: 'task', project_id: projectId, archived: false, resource_owner_user_id: owner }],
			})
		if (path.endsWith('/sync/taskUserAcls') || path.endsWith('/sync/taskOrganizationAcls'))
			return Response.json({ rows: [] })
		throw new Error('Unexpected backend operation')
	}) as typeof fetch
	try {
		const source = orchestratorSource(
			{ environment: 'local', apiOrigin: 'http://localhost:1', syncOrigin: 'http://localhost:2' },
			async () => 'test-orchestrator-token',
			'user',
		)
		const service = createOrchestrator(source, 'exact starter')
		const input = { projectId: 'project', sessionId: 'session' }
		assert.equal((await service.instructions(input)).text, 'exact starter')
		assert.deepEqual(calls.find((call) => call.path.endsWith('/projects/v2/get'))?.body, { projectId })
		assert.deepEqual(calls.find((call) => call.path.endsWith('/sync/sessions'))?.body.where, {
			type: 'comparison',
			field: ['id'],
			operator: 'eq',
			value: 'session',
		})
		for (status of ['ready_for_launch', 'waiting_for_workspace', 'launching'])
			await assert.rejects(service.validate(input), /Wait for a starting session/)
		status = 'ready_for_input'
		assert.equal((await service.validate(input)).sessionId, 'session')
		projectId = 'another-project'
		await assert.rejects(service.validate(input), /active session in this project/)
		projectId = 'project'
		owner = 'another-user'
		await assert.rejects(service.validate(input), /session you can prompt/)
		assert(calls.every((call) => call.path.includes('/sync/') || call.path.endsWith('/projects/v2/get')))
	} finally {
		globalThis.fetch = original
	}
})
