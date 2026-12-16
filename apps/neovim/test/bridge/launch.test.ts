import assert from 'node:assert/strict'
import { test } from 'node:test'

import { LaunchTaskDraftInputSchema } from '@humanlayer/riptide-api-contract/api/tasks/launch-draft'
import { CreateTaskV2InputSchema } from '@humanlayer/riptide-api-contract/api/tasks/v2/create'

import { launchAdapter } from '../../bridge/src/adapters/launch.ts'
import { createTasks, presets } from '../../bridge/src/services/tasks.ts'
import { config, launchInput, projectId, repository, taskFixture } from './task-fixture.ts'

test('all existing presets use current contracts, source recipes, stable IDs, and chosen host', async () => {
	for (const preset of presets) {
		const source = taskFixture()
		if (preset.id === 'rpi')
			source.sources = async () => ({ [repository.repositoryIdentity]: { kind: 'managed_clone' } })
		let writes = 0
		source.create = async (input) => {
			writes++
			assert(CreateTaskV2InputSchema.safeParse(input).success)
			assert.equal(input.projectId, projectId)
			assert.equal(input.firstSession.hostId, launchInput.hostId)
			assert.equal(input.workspaceId, input.taskId)
			assert.equal(input.sessionId, input.firstSession.id)
			assert.equal(input.workflowType, preset.workflowType)
			assert.equal(input.repositories[0]?.setupCommand, 'bun install')
			assert.equal(input.repositories[0]?.branch, input.slug)
			assert.equal(input.autoAdvancePlanToWorktree, false)
			if (preset.id === 'freeform') assert.equal(input.firstSession.text, launchInput.prompt)
			if (preset.id === 'rpi' || preset.id === 'prd-tdd') {
				assert.match(input.firstSession.text, /rpi:create-research-questions/)
				assert.equal(input.firstSession.permissionsMode, 'bypass')
				assert.equal(input.autoAdvanceQuestionsToResearch, true)
			}
			if (preset.id === 'small') {
				assert.equal(input.firstSession.intent, 'implementation')
				assert.equal(input.autoAdvanceImplementationToPr, true)
				assert.match(input.taskContent ?? '', /rpi:describe-pr/)
			}
			if (preset.id === 'exploratory') {
				assert.match(input.firstSession.text, /rpi:implement-plan/)
				assert.equal(input.autoAdvanceImplementationToPr, false)
			}
			return { taskId: input.taskId, sessionId: input.firstSession.id as string, result: 'already-exists' }
		}
		const service = createTasks(source, () => 'user')
		const prepared = await service.prepare({ ...launchInput, preset: preset.id })
		assert.equal(writes, 0, 'Preparation never mutates the backend')
		assert.equal(prepared.hostId, launchInput.hostId)
		assert.equal(prepared.prompt, launchInput.prompt)
		assert.equal((await service.create(prepared)).outcome, 'created')
		await assert.rejects(service.create(prepared))
		assert.equal(writes, 1)
	}
})

test('directory fallback uses launchDraft without invented paths or workspace setup', async () => {
	const source = taskFixture()
	source.create = async () => {
		throw new Error('Wrong launch path')
	}
	source.launchDraft = async (input) => {
		assert(LaunchTaskDraftInputSchema.safeParse(input).success)
		assert.equal(input.defaultWorkingDirectory, '/chosen/host/directory')
		assert.equal(input.firstSession.workingDirectory, '/chosen/host/directory')
		assert.equal(input.workspaceSpec, undefined)
		assert.equal(input.worktreeTiming, 'later')
		return { taskId: input.draftId, firstSessionId: input.firstSession.id, outcome: 'already-launched' }
	}
	const service = createTasks(source, () => 'user')
	const input = { ...launchInput, projectId: undefined, directory: '/chosen/host/directory' }
	const prepared = await service.prepare(input)
	assert.equal((await service.create(prepared)).outcome, 'created')
	await assert.rejects(service.prepare({ ...input, directory: 'relative' }))
	await assert.rejects(service.prepare({ ...input, directory: undefined }))
})

test('missing sources, mismatched or archived project, offline host, unknown preset, invalid config block launch', async () => {
	for (const patch of [
		{ sources: async () => ({}) },
		{ sources: async () => ({ [repository.repositoryIdentity]: { kind: 'unknown' as const } }) },
		{ hosts: async () => [] },
		{
			project: async () => {
				const read = await taskFixture().project(projectId, launchInput.hostId)
				read.project.id = '019b0df1-0000-7000-8000-000000000099'
				return read
			},
		},
		{
			project: async () => {
				const read = await taskFixture().project(projectId, launchInput.hostId)
				read.project.archived = true
				return read
			},
		},
	])
		await assert.rejects(createTasks({ ...taskFixture(), ...patch }, () => 'user').prepare(launchInput))
	for (const patch of [
		{ preset: 'invented' },
		{ repositoryIdentity: 'missing' },
		{ agent: 'invented' },
		{ permissionsMode: 'invented' },
		{ prompt: '   ' },
	]) {
		await assert.rejects(createTasks(taskFixture(), () => 'user').prepare({ ...launchInput, ...patch }))
	}
	const source = taskFixture(),
		service = createTasks(source, () => 'user')
	const prepared = await service.prepare(launchInput)
	source.sources = async () => ({ [repository.repositoryIdentity]: { kind: 'managed_clone' } })
	assert.equal((await service.create(prepared)).outcome, 'rejected', 'Changed setup/source requires a fresh preview')
})

test('project and selected default repository resolve against the chosen host, preserving the whole recipe', async () => {
	const source = taskFixture(),
		service = createTasks(source, () => 'user')
	const second = {
		...repository,
		repositoryIdentity: 'github.com/example/second',
		remoteUrl: 'https://github.com/example/second.git',
		default: false,
	}
	source.project = async (id, hostId) => {
		assert.equal(id, projectId)
		assert.equal(hostId, launchInput.hostId)
		const read = await taskFixture().project(id, hostId)
		read.project.repositories.push(second)
		return read
	}
	source.sources = async (id, hostId) => {
		assert.equal(id, projectId)
		assert.equal(hostId, launchInput.hostId)
		return {
			[repository.repositoryIdentity]: { kind: 'filesystem', path: '/chosen/host/source' },
			[second.repositoryIdentity]: { kind: 'managed_clone' },
		}
	}
	source.create = async (input) => {
		assert.equal(input.repositories.length, 2)
		assert.equal(input.defaultRepositoryIdentity, second.repositoryIdentity)
		assert.equal(input.repositories[0]?.default, false)
		assert.equal(input.repositories[1]?.default, true)
		return { taskId: input.taskId, sessionId: input.firstSession.id as string, result: 'created' }
	}
	const options = await service.options({ hostId: launchInput.hostId, projectId })
	assert.equal(options.repositories.length, 2)
	const prepared = await service.prepare({ ...launchInput, repositoryIdentity: second.repositoryIdentity })
	assert.equal((await service.create(prepared)).outcome, 'created')
})

test('uncertain create is not replayed, duplicate in-flight creation is blocked, read-only reconciliation survives bridge state loss', async () => {
	const source = taskFixture()
	let writes = 0
	let ids = { taskId: '', sessionId: '' }
	source.create = async (input) => {
		writes++
		ids = { taskId: input.taskId, sessionId: input.firstSession.id as string }
		throw new Error('Accepted, response lost')
	}
	source.task = async (id) => ({ id, name: 'Created', owner: 'user', archived: false })
	source.session = async (id) => ({ id, taskId: ids.taskId, creator: 'user', archived: false, status: 'running' })
	const service = createTasks(source, () => 'user'),
		prepared = await service.prepare(launchInput)
	const pending = service.create(prepared)
	await assert.rejects(service.create(prepared))
	assert.equal((await pending).outcome, 'unknown')
	await assert.rejects(service.create(prepared))
	service.clear()
	assert.equal((await createTasks(source, () => 'user').reconcile(ids)).outcome, 'created')
	assert.equal((await createTasks(source, () => 'another-user').reconcile(ids)).outcome, 'unconfirmed')
	assert.equal(writes, 1)
})

test('production launch adapter sends authenticated contract payloads once, never retries lost mutation responses', async () => {
	const original = globalThis.fetch,
		calls: string[] = []
	globalThis.fetch = (async (input: RequestInfo | URL, init?: RequestInit) => {
		const request = new Request(input, init),
			path = new URL(request.url).pathname
		calls.push(path)
		assert.equal(request.headers.get('Authorization'), 'Bearer fake-token')
		const body = JSON.parse(await request.text())
		if (path.endsWith('/projects/v2/get')) {
			assert.deepEqual(body, { projectId, hostId: launchInput.hostId })
			return Response.json(await taskFixture().project(projectId, launchInput.hostId))
		}
		if (path.endsWith('/projects/v2/repositorySources/get')) {
			assert.deepEqual(body, { projectId, hostId: launchInput.hostId })
			return Response.json({
				projectId,
				hostId: launchInput.hostId,
				sources: await taskFixture().sources(projectId, launchInput.hostId),
			})
		}
		if (path.endsWith('/tasks/v2/create')) {
			assert(CreateTaskV2InputSchema.safeParse(body).success)
			throw new Error('response lost')
		}
		if (path.endsWith('/tasks/launchDraft')) {
			assert(LaunchTaskDraftInputSchema.safeParse(body).success)
			throw new Error('response lost')
		}
		throw new Error('Unexpected endpoint')
	}) as unknown as typeof fetch
	try {
		const adapter = launchAdapter(config, async () => 'fake-token')
		assert.equal((await adapter.project(projectId, launchInput.hostId)).project.id, projectId)
		assert.equal(
			(await adapter.sources(projectId, launchInput.hostId))[repository.repositoryIdentity]?.kind,
			'filesystem',
		)
		const source = { ...taskFixture(), create: adapter.create, launchDraft: adapter.launchDraft }
		const service = createTasks(source, () => 'user')
		assert.equal((await service.create(await service.prepare(launchInput))).outcome, 'unknown')
		assert.equal(
			(
				await service.create(
					await service.prepare({ ...launchInput, projectId: undefined, directory: '/explicit' }),
				)
			).outcome,
			'unknown',
		)
		assert.equal(calls.length, 4)
	} finally {
		globalThis.fetch = original
	}
})

test('bridge recovery invalidates preparation and blocks creation that was awaiting preflight reads', async () => {
	const source = taskFixture(),
		service = createTasks(source, () => 'user')
	const prepared = await service.prepare(launchInput)
	let writes = 0
	source.create = async (input) => {
		writes++
		return { taskId: input.taskId, sessionId: input.firstSession.id as string, result: 'created' }
	}
	const originalHosts = source.hosts
	source.hosts = async () => {
		service.clear()
		return originalHosts()
	}
	assert.equal((await service.create(prepared)).outcome, 'rejected')
	await assert.rejects(service.create(prepared))
	assert.equal(writes, 0)
})

test('full launch settings validate model effort and persist it on both first-session routes', async () => {
	for (const directory of [false, true]) {
		const source = taskFixture()
		let effort: unknown
		const create = source.create,
			launchDraft = source.launchDraft
		source.create = async (input) => {
			effort = input.firstSession.effort
			return create(input)
		}
		source.launchDraft = async (input) => {
			effort = input.firstSession.effort
			return launchDraft(input)
		}
		const service = createTasks(source, () => 'user')
		const input = {
			...launchInput,
			effort: 'high',
			...(directory ? { projectId: undefined, directory: '/host/directory' } : {}),
		}
		const prepared = await service.prepare(input)
		assert.equal(prepared.effort, 'high')
		assert.equal((await service.create(prepared)).outcome, 'created')
		assert.equal(effort, 'high')
		for (const invalid of [{ effort: 'invented' }, { model: 'invented' }, { provider: 'codex' }])
			await assert.rejects(service.prepare({ ...input, ...invalid }))
		source.models = async () => []
		await assert.rejects(service.prepare(input))
	}
})
