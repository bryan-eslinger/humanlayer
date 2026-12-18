import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { lookup } from 'node:dns/promises'
import { cp, mkdir, mkdtemp, readFile, realpath, rm, stat, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

import { apiClient } from '../../bridge/src/adapters/api.ts'
import { cliAuthDeps, createAuth } from '../../bridge/src/adapters/auth.ts'
import { configFrom } from '../../bridge/src/adapters/config.ts'
import { launchAdapter } from '../../bridge/src/adapters/launch.ts'
import { verifyPrivateEvidence } from '../smoke/workspace.test.ts'

// This harness deliberately never provisions services, discovers production routes, or deletes fixtures.
async function main() {
	assert.equal(
		process.env.HUMANLAYER_NVIM_LIVE,
		'disposable-local-only',
		'Blocked: set HUMANLAYER_NVIM_LIVE=disposable-local-only to authorize disposable local fixture creation and agent usage',
	)
	const root = fileURLToPath(new URL('../../../../', import.meta.url))
	const app = fileURLToPath(new URL('../../', import.meta.url))
	const stackId = process.env.HUMANLAYER_NVIM_LIVE_STACK
	assert(
		stackId && /^[a-z0-9-]+$/.test(stackId),
		'Blocked: set HUMANLAYER_NVIM_LIVE_STACK to the verified worktree devstack ID',
	)
	const status = spawnSync('bun', ['--bun', 'apps/devstack/src/cli.ts', 'status', '--stack', stackId, '--json'], {
		cwd: root,
		encoding: 'utf8',
		timeout: 30_000,
	})
	assert.equal(status.status, 0, 'Blocked: devstack status failed')
	const stack = JSON.parse(status.stdout) as {
		id: string
		worktreePath: string
		generatedEnvFresh: boolean
		localOrganization?: { id: string }
		apiHealth?: { status: string }
		routes: { api: string; sync: string }
	}
	assert.equal(stack.id, stackId)
	assert.equal(
		await realpath(stack.worktreePath),
		await realpath(root),
		'Blocked: devstack belongs to another worktree',
	)
	assert(
		stack.generatedEnvFresh && stack.localOrganization?.id && stack.apiHealth?.status === 'passed',
		'Blocked: configure the local organization, fresh devstack environment, and healthy API using the test-it-locally workflow',
	)
	for (const kind of ['api', 'sync'] as const) {
		const url = new URL(stack.routes[kind])
		assert.equal(
			url.origin,
			`https://${kind}.${stackId}.localhost`,
			'Blocked: only generated local devstack routes are allowed',
		)
		const addresses = await lookup(url.hostname, { all: true })
		assert(
			addresses.length && addresses.every((row) => row.address.startsWith('127.') || row.address === '::1'),
			'Blocked: local routes must resolve to loopback',
		)
	}
	const config = configFrom({ environment: 'dev', apiOrigin: stack.routes.api, syncOrigin: stack.routes.sync })
	const auth = createAuth(config, await cliAuthDeps())
	const identity = await auth.initialize()
	assert.equal(
		identity.organizationId,
		stack.localOrganization.id,
		'Blocked: CLI login does not match the verified local organization',
	)
	const projectId = process.env.HUMANLAYER_NVIM_LIVE_PROJECT
	const hostId = process.env.HUMANLAYER_NVIM_LIVE_HOST
	const model = process.env.HUMANLAYER_NVIM_LIVE_MODEL
	assert(
		projectId && hostId && model,
		'Blocked: set HUMANLAYER_NVIM_LIVE_PROJECT, HUMANLAYER_NVIM_LIVE_HOST, and HUMANLAYER_NVIM_LIVE_MODEL for disposable configured work',
	)
	const api = apiClient(config.apiOrigin, await auth.token())
	const { project } = await api.projects.v2.get({ projectId })
	assert(
		project.name.startsWith('neovim-acceptance-') && !project.archived,
		'Blocked: project name must start with neovim-acceptance-',
	)
	assert(
		project.repositories.length && project.repositories.every((row) => !row.setupCommand),
		'Blocked: use a disposable configured project with no setup commands',
	)
	const launch = launchAdapter(config, () => auth.token())
	const models = await launch.models(hostId)
	const available = models.find((row) => row.provider === 'anthropic' && row.value === model)
	const effort = process.env.HUMANLAYER_NVIM_LIVE_EFFORT
	assert(
		available && effort && available.effortLevels.includes(effort),
		'Blocked: choose an online host model and explicit supported effort',
	)
	const sources = await launch.sources(projectId, hostId)
	assert(
		project.repositories.every(
			(repository) =>
				sources[repository.repositoryIdentity] && sources[repository.repositoryIdentity]!.kind !== 'unknown',
		),
		'Blocked: configure every disposable repository source on the selected host',
	)
	const preset = process.env.HUMANLAYER_NVIM_LIVE_WORKFLOW ?? 'freeform'
	assert(['freeform', 'rpi', 'prd-tdd'].includes(preset), 'Blocked: choose freeform, rpi, or prd-tdd')
	for (const [key, suffix] of [
		['HUMANLAYER_TEST_TELESCOPE', 'lua/telescope/pickers.lua'],
		['HUMANLAYER_TEST_PLENARY', 'lua/plenary/init.lua'],
		['HUMANLAYER_TEST_RENDER_MARKDOWN', 'lua/render-markdown/init.lua'],
		['HUMANLAYER_TEST_PARSERS', 'parser/markdown.so'],
		['HUMANLAYER_TEST_PARSERS', 'parser/markdown_inline.so'],
	]) {
		assert(process.env[key!], `Blocked: set ${key} to the installed runtime`)
		await stat(join(process.env[key!]!, suffix!))
	}
	const node = process.env.HUMANLAYER_TEST_NODE ?? 'node'
	const version = spawnSync(node, ['--version'], { encoding: 'utf8' })
	assert(version.status === 0 && Number(version.stdout.match(/^v(\d+)/)?.[1]) >= 24, 'Blocked: Node 24+ is required')
	const temporary = await mkdtemp(join(tmpdir(), 'humanlayer-neovim-live-'))
	let completed = false
	try {
		const runtime = join(temporary, 'install')
		await mkdir(runtime)
		for (const directory of ['lua', 'plugin', 'dist'])
			await cp(join(app, directory), join(runtime, directory), { recursive: true })
		const marker = `neovim-acceptance-${preset}-${Date.now()}`
		const fixture = {
			config,
			organizationId: identity.organizationId,
			projectId,
			hostId,
			model,
			effort,
			preset,
			marker,
			repositoryIdentity: project.repositories[0]?.repositoryIdentity,
		}
		await writeFile(join(temporary, 'fixture.json'), JSON.stringify(fixture), { mode: 0o600 })
		const runEditor = (phase: string) => {
			const result = spawnSync(
				process.env.HUMANLAYER_TEST_NVIM ?? 'nvim',
				['--headless', '-u', 'NONE', '-i', 'NONE', '-l', join(app, 'test/live/acceptance.lua')],
				{
					cwd: temporary,
					encoding: 'utf8',
					timeout: 240_000,
					env: {
						...process.env,
						HUMANLAYER_LIVE_DIRECTORY: temporary,
						HUMANLAYER_TEST_RUNTIME: runtime,
						HUMANLAYER_LIVE_PHASE: phase,
						HUMANLAYER_TEST_NODE: node,
						XDG_STATE_HOME: join(temporary, 'state'),
						XDG_DATA_HOME: join(temporary, 'data'),
						XDG_CACHE_HOME: join(temporary, 'cache'),
						XDG_CONFIG_HOME: join(temporary, 'config'),
					},
				},
			)
			// Do not dump live transcript/tool/error bodies into test logs.
			assert.equal(
				result.status,
				0,
				'Live editor acceptance failed or timed out. Inspect only the named disposable task in your local client; no mutation is retried',
			)
		}
		runEditor('create')
		const evidence = JSON.parse(await readFile(join(temporary, 'evidence.json'), 'utf8')) as {
			taskId: string
			sessionId: string
			commentId?: string
			nextSessionId?: string
			nextLabel?: string
			operationId?: string
			queueIds?: string[]
		}
		const where = { type: 'comparison' as const, field: ['id'], operator: 'eq' as const, value: evidence.taskId }
		const task = (await api.sync.tasks({ where, limit: 1 })).rows.find((row) => row.id === evidence.taskId)
		assert.equal(task?.project_id, projectId)
		assert.equal(task?.name, marker)
		assert.equal(
			task?.workflow_type,
			preset === 'prd-tdd' ? 'prd_tdd' : preset === 'rpi' ? 'outline_only' : 'freeform',
		)
		const session = (
			await api.sync.sessions({ where: { ...where, value: evidence.sessionId }, limit: 1 })
		).rows.find((row) => row.id === evidence.sessionId)
		assert.equal(session?.task_id, evidence.taskId)
		assert.equal(session?.model, model)
		assert.equal(session?.effort, effort)
		assert.equal(session?.coding_agent, 'claude')
		assert.equal(session?.permissions_mode, preset === 'freeform' ? 'default' : 'bypass')
		const before = await api.sessions.events.list({ sessionId: evidence.sessionId, limit: 1000, offset: 0 })
		assert(before.rows.length > 0, 'No canonical conversation evidence')
		assert.equal(new Set(before.rows.map((event) => event.id)).size, before.rows.length)
		if (preset !== 'freeform') {
			assert(evidence.nextSessionId && evidence.nextLabel)
			const siblings = (
				await api.sync.sessions({
					where: { ...where, field: ['task_id'], value: evidence.taskId },
					limit: 1000,
				})
			).rows
			const next = siblings.find((row) => row.id === evidence.nextSessionId)
			assert(next, 'Explicit next-phase session was not stored')
			assert.equal(next.model, model)
			assert.equal(next.effort, effort)
			assert.equal(next.permissions_mode, 'bypass')
			assert.equal(siblings.filter((row) => row.id === evidence.nextSessionId).length, 1)
		} else {
			assert(evidence.commentId)
			const comment = (
				await api.sync.v2.diffComments({ where: { ...where, value: evidence.commentId }, limit: 1 })
			).rows.find((row) => row.id === evidence.commentId)
			assert(comment?.anchor_json, 'Captured anchor was not persisted')
			assert.equal(comment.is_resolved, false, 'Delivery must leave the stored thread open')
			assert(evidence.operationId && evidence.queueIds)
			const operation = await api.sessions.queuedMessages.operation({
				sessionId: evidence.sessionId,
				operationId: evidence.operationId,
			})
			assert.equal(operation.result?.changes, 'committed')
			assert.equal(operation.result?.delivery.state, 'none')
			const queued = await api.sessions.queuedMessages.read({ sessionId: evidence.sessionId })
			assert.deepEqual(
				queued.messages.map((row) => row.id),
				evidence.queueIds,
				'Native copy/reorder did not preserve exact pending identities/order',
			)
		}
		runEditor('restore')
		const after = await api.sessions.events.list({ sessionId: evidence.sessionId, limit: 1000, offset: 0 })
		assert.equal(
			after.rows.filter((event) => JSON.stringify(event).includes(`${marker}: unsent restart check`)).length,
			0,
			'Editor restart submitted an unsent draft',
		)
		assert.equal(new Set(after.rows.map((event) => event.id)).size, after.rows.length)
		await verifyPrivateEvidence(join(temporary, 'state'))
		process.stdout.write(
			`Local ${preset} journey passed for disposable task ${evidence.taskId}. Fixtures were not deleted. This does not establish the one-week daily-use gate.\n`,
		)
		completed = true
	} finally {
		if (completed) await rm(temporary, { recursive: true, force: true })
		else
			process.stderr.write(
				`Private local evidence and drafts retained at ${temporary}. Inspect named fixtures and reconcile unknown outcomes before removing this directory; do not rerun blindly.\n`,
			)
	}
}
await main().catch(() => {
	process.stderr.write(
		'Local acceptance blocked or failed. Check devstack status, local CLI login, disposable fixture inputs, installed runtimes, trusted local TLS, and local task state. No live response bodies or credentials are logged.\n',
	)
	process.exitCode = 1
})
