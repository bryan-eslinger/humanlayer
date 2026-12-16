import assert from 'node:assert/strict'
import { test } from 'node:test'

import { launchAdapter } from '../../bridge/src/adapters/launch.ts'
import { workflowSource } from '../../bridge/src/adapters/workflow.ts'
import {
	createWorkflow,
	type WorkflowSession,
	type WorkflowSource,
	type WorkflowTask,
} from '../../bridge/src/services/workflow.ts'
import { config, launchInput, projectId, taskFixture } from './task-fixture.ts'

const taskId = '019b0df1-0000-7000-8000-000000000010'
const sourceId = '019b0df1-0000-7000-8000-000000000011'
function fixture(project = false) {
	const task: WorkflowTask = {
		id: taskId,
		slug: 'example-task',
		workflowType: 'prd_tdd',
		worktreeTiming: 'never',
		projectId: project ? projectId : null,
		workspaceId: project ? taskId : null,
		archived: false,
	}
	const sessions: WorkflowSession[] = [
		{
			id: sourceId,
			taskId,
			createdAt: 1,
			labels: ['rpi:research'],
			hostId: launchInput.hostId,
			workingDirectory: '/host/task',
			archived: false,
		},
	]
	const writes: unknown[] = []
	const source: WorkflowSource = {
		task: async () => task,
		sessions: async () => sessions,
		launch: async (input) => {
			writes.push(input)
			assert(!project)
			return input.id!
		},
		create: async (input) => {
			writes.push(input)
			assert(project)
			return input.sessionId!
		},
	}
	const tasks = taskFixture()
	const service = createWorkflow(source, tasks)
	const input = {
		...launchInput,
		prompt: '/rpi:create-prd .humanlayer/tasks/example-task',
		taskId,
		sessionId: sourceId,
		target: 'rpi:design-prd',
		effort: 'high',
	}
	return { task, sessions, writes, source, tasks, service, input }
}

test('explicit next sessions route directory/project contracts with fixed full settings and exact skill', async () => {
	for (const project of [false, true]) {
		const f = fixture(project)
		const read = await f.service.inspect(f.input)
		assert.equal(read.current, 'rpi:research')
		assert.equal(read.next?.command, '/rpi:create-prd')
		assert.equal(f.writes.length, 0)
		const prepared = await f.service.prepare(f.input)
		f.input.model = 'newer editor setting'
		assert.equal(f.writes.length, 0)
		assert.equal(prepared.route, project ? 'project' : 'directory')
		assert.equal((await f.service.create(prepared)).outcome, 'created')
		await assert.rejects(f.service.create(prepared))
		assert.equal(f.writes.length, 1)
		const payload = f.writes[0] as Record<string, unknown>
		assert.equal(payload.text, '/rpi:create-prd .humanlayer/tasks/example-task')
		assert.equal(payload.effort, 'high')
		assert.equal(payload.permissionsMode, 'default')
		assert.equal(payload.codingAgent, 'claude')
		assert.equal(payload.model, 'opus')
		assert.equal(payload.workspaceId, project ? taskId : undefined)
		assert.equal(payload.workingDirectory, project ? undefined : '/host/task')
	}
})

test('RPI, outline, PRD/TDD and freeform keep distinct sequences; suggestions use established skill labels', async () => {
	for (const [workflow, current, expected] of [
		['rpi', 'structure', '/rpi:create-plan'],
		['outline_only', 'structure', '/rpi:implement-outline'],
		['prd_tdd', 'design-prd', '/rpi:create-tdd'],
		['prd_tdd', 'design-tdd', '/rpi:create-structure-outline'],
		['oneshot', 'implementation', '/rpi:describe-pr'],
		['freeform', 'research', undefined],
	] as const) {
		const f = fixture()
		f.task.workflowType = workflow
		f.sessions[0]!.labels = [`rpi:${current}`]
		assert.equal((await f.service.inspect(f.input)).next?.command, expected)
		assert.equal(f.writes.length, 0)
	}
	const f = fixture()
	f.task.worktreeTiming = 'later'
	f.sessions[0]!.labels = ['rpi:structure']
	assert.equal((await f.service.inspect(f.input)).next?.command, '/rpi:setup-worktree')
	f.sessions[0]!.suggestion = 'iterate-research'
	assert.equal((await f.service.inspect(f.input)).next?.command, '/rpi:iterate-research')
})

test('reuse only newer unarchived matching siblings, including one arriving after preparation', async () => {
	const f = fixture()
	f.sessions.push(
		{ ...f.sessions[0]!, id: 'old', createdAt: 0, labels: ['rpi:design-prd'] },
		{ ...f.sessions[0]!, id: 'archived', createdAt: 2, archived: true, labels: ['rpi:design-prd'] },
	)
	const prepared = await f.service.prepare(f.input)
	f.sessions.push({ ...f.sessions[0]!, id: 'new', createdAt: 3, labels: ['rpi:design-prd'] })
	assert.equal((await f.service.create(prepared)).sessionId, 'new')
	assert.equal((await f.service.prepare(f.input)).sessionId, 'new')
	assert.equal(f.writes.length, 0)
})

test('missing unsupported placement, invalid models/efforts and stale target block without writes', async () => {
	for (const change of [
		(f: ReturnType<typeof fixture>) => {
			f.task.slug = null
		},
		(f: ReturnType<typeof fixture>) => {
			f.task.projectId = projectId
		},
		(f: ReturnType<typeof fixture>) => {
			f.sessions[0]!.workingDirectory = 'relative'
		},
		(f: ReturnType<typeof fixture>) => {
			f.input.model = 'invented'
		},
		(f: ReturnType<typeof fixture>) => {
			f.input.effort = 'invented'
		},
		(f: ReturnType<typeof fixture>) => {
			f.input.target = 'rpi:design-tdd'
		},
		(f: ReturnType<typeof fixture>) => {
			f.task.archived = true
		},
	]) {
		const f = fixture()
		change(f)
		await assert.rejects(f.service.prepare(f.input))
		assert.equal(f.writes.length, 0)
	}
	const f = fixture(true)
	const prepared = await f.service.prepare(f.input)
	f.task.workspaceId = sourceId
	assert.equal((await f.service.create(prepared)).outcome, 'rejected')
	assert.equal(f.writes.length, 0)
})

test('unknown launch is one-shot, survives service loss by identity lookup, absent is still unconfirmed', async () => {
	const f = fixture()
	f.source.launch = async (input) => {
		f.writes.push(input)
		f.sessions.push({ ...f.sessions[0]!, id: input.id!, labels: [], createdAt: 2 })
		throw new Error('Response lost')
	}
	const prepared = await f.service.prepare(f.input)
	const pending = f.service.create(prepared)
	await assert.rejects(f.service.create(prepared))
	assert.equal((await pending).outcome, 'unknown')
	f.service.clear()
	await assert.rejects(f.service.create(prepared))
	const restarted = createWorkflow(f.source, f.tasks)
	assert.equal((await restarted.reconcile(prepared)).outcome, 'created')
	assert.equal((await restarted.reconcile({ taskId, sessionId: 'missing' })).outcome, 'unconfirmed')
	assert.equal(f.writes.length, 1)
})

test('production workflow and model adapters scope authenticated reads and dispatch each supported route once', async () => {
	const original = globalThis.fetch,
		calls: string[] = []
	const f = fixture()
	globalThis.fetch = (async (input: RequestInfo | URL, init?: RequestInit) => {
		const request = new Request(input, init),
			path = new URL(request.url).pathname,
			body = JSON.parse(await request.text())
		assert.equal(request.headers.get('Authorization'), 'Bearer fake-token')
		calls.push(path)
		if (path.endsWith('/sync/tasks')) {
			assert.deepEqual(body.where, { type: 'comparison', field: ['id'], operator: 'eq', value: taskId })
			return Response.json({
				rows: [
					{
						id: taskId,
						slug: 'example-task',
						workflow_type: 'prd_tdd',
						worktree_timing: 'never',
						project_id: null,
						workspace_id: null,
						archived: false,
					},
				],
			})
		}
		if (path.endsWith('/sync/sessions')) {
			assert.deepEqual(body.where, { type: 'comparison', field: ['task_id'], operator: 'eq', value: taskId })
			return Response.json({
				rows: [
					{
						id: sourceId,
						task_id: taskId,
						created_at: '1',
						labels: [{ name: 'rpi:research', title: 'research' }],
						host_id: launchInput.hostId,
						working_directory: '/host/task',
						archived: false,
						next_step_suggestions: [
							{ extraction: { type: 'none' } },
							{ extraction: { type: 'next_step_found', nextStepType: 'iterate-research' } },
						],
					},
				],
			})
		}
		if (path.endsWith('/sync/onlineHosts')) {
			assert.equal(body.where.value, launchInput.hostId)
			const model = {
				provider: 'anthropic',
				value: 'opus',
				label: 'Opus',
				effortLevels: ['high'],
				supportsAutoMode: true,
			}
			return Response.json({
				rows: [
					{
						host_id: launchInput.hostId,
						status: 'online',
						supported_models: {
							anthropic: { status: 'ok', models: [model, { ...model, hidden: true, value: 'hidden' }] },
							codex: {
								status: 'unavailable',
								models: [{ ...model, provider: 'codex', value: 'unavailable' }],
							},
						},
					},
				],
			})
		}
		if (path.endsWith('/sessions/launch') || path.endsWith('/sessions/v2/create')) {
			assert.equal(body.taskId, taskId)
			assert.equal(body.effort, 'high')
			assert.equal(body.text, '/rpi:create-prd .humanlayer/tasks/example-task')
			assert.equal(body.workspaceId, path.endsWith('/launch') ? undefined : projectId)
			throw new Error('Accepted response lost')
		}
		throw new Error(`Unexpected endpoint: ${path}`)
	}) as typeof fetch
	try {
		const source = workflowSource(config, async () => 'fake-token')
		const models = await launchAdapter(config, async () => 'fake-token').models(launchInput.hostId)
		assert.deepEqual(
			models.map((model) => model.value),
			['opus'],
		)
		assert.equal((await source.task(taskId))?.slug, 'example-task')
		assert.equal(
			(await source.sessions(taskId))[0]?.suggestion,
			undefined,
			'A newer no-step extraction must not revive an older suggestion',
		)
		for (const project of [false, true]) {
			const local = fixture(project)
			local.task.workspaceId = project ? projectId : null
			const service = createWorkflow({ ...local.source, create: source.create, launch: source.launch }, f.tasks)
			assert.equal((await service.create(await service.prepare(local.input))).outcome, 'unknown')
		}
		assert.equal(calls.length, 5, 'Only three scoped reads and two explicit writes; no retry')
	} finally {
		globalThis.fetch = original
	}
})

test('recovery or changed host catalog/command during preflight cannot dispatch', async () => {
	for (const update of [
		(f: ReturnType<typeof fixture>) => {
			f.tasks.models = async () => []
		},
		(f: ReturnType<typeof fixture>) => {
			f.sessions[0]!.suggestion = 'iterate-prd'
		},
		(f: ReturnType<typeof fixture>) => {
			f.task.projectId = projectId
		},
		(f: ReturnType<typeof fixture>) => {
			const hosts = f.tasks.hosts
			f.tasks.hosts = async () => {
				f.service.clear()
				return hosts()
			}
		},
	]) {
		const f = fixture(),
			prepared = await f.service.prepare(f.input)
		update(f)
		assert.equal((await f.service.create(prepared)).outcome, 'rejected')
		assert.equal(f.writes.length, 0)
	}
})
