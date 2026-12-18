import assert from 'node:assert/strict'
import { spawnSync, type SpawnSyncReturns } from 'node:child_process'
import { cp, mkdir, mkdtemp, readFile, rm, stat } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

import { verifyArtifactReview } from './artifact-review.test.ts'
import { concurrentDrafts, verifyConversation } from './conversation.test.ts'
import { verifyLaunch } from './launch.test.ts'
import { verifyOrchestration } from './orchestration.test.ts'
import { verifyRequests } from './requests.test.ts'
import { verifyReview } from './review.test.ts'
import { verifyPrivateEvidence, verifyWorkspace } from './workspace.test.ts'

const suite = process.argv[2]
assert(['headless', 'smoke'].includes(suite), 'Choose headless or smoke')
const app = fileURLToPath(new URL('../../', import.meta.url))
const nvim = process.env.HUMANLAYER_TEST_NVIM ?? 'nvim'
const node = process.env.HUMANLAYER_TEST_NODE ?? process.execPath
const telescope = process.env.HUMANLAYER_TEST_TELESCOPE
const plenary = process.env.HUMANLAYER_TEST_PLENARY
const renderer = process.env.HUMANLAYER_TEST_RENDER_MARKDOWN
const parsers = process.env.HUMANLAYER_TEST_PARSERS
const runtimeVersion = spawnSync(node, ['--version'], { encoding: 'utf8' })
assert.equal(runtimeVersion.status, 0, 'Node is required')
assert(Number(runtimeVersion.stdout.match(/^v(\d+)/)?.[1]) >= 24, 'Node 24+ is required')
const version = spawnSync(nvim, ['--version'], { encoding: 'utf8' })
assert.equal(version.status, 0, `Neovim 0.10+ is required: ${version.error?.message ?? version.stderr}`)
assert(telescope && plenary, 'Set HUMANLAYER_TEST_TELESCOPE and HUMANLAYER_TEST_PLENARY to installed runtimes')
await stat(join(telescope, 'lua/telescope/pickers.lua'))
await stat(join(plenary, 'lua/plenary/init.lua'))
assert(
	renderer && parsers,
	'Set HUMANLAYER_TEST_RENDER_MARKDOWN and HUMANLAYER_TEST_PARSERS to installed renderer and parser runtimes; see apps/neovim/README.md',
)
await stat(join(renderer, 'lua/render-markdown/init.lua'))
const parserSuffix = process.platform === 'win32' ? 'dll' : 'so'
for (const language of ['markdown', 'markdown_inline']) {
	await stat(join(parsers, `parser/${language}.${parserSuffix}`)).catch(() => {
		throw new Error(
			`Install the ${language} Tree-sitter parser in HUMANLAYER_TEST_PARSERS/parser; see apps/neovim/README.md`,
		)
	})
}
const temporary = await mkdtemp(join(tmpdir(), 'humanlayer-neovim-'))
let completed = false
try {
	const runtime = join(temporary, 'install')
	await mkdir(runtime)
	for (const directory of ['lua', 'plugin', 'doc'])
		await cp(join(app, directory), join(runtime, directory), { recursive: true })
	if (suite === 'smoke') {
		await cp(join(app, 'dist'), join(runtime, 'dist'), { recursive: true })
		const bundle = await readFile(join(runtime, 'dist/bridge.js'), 'utf8')
		assert.doesNotMatch(
			bundle,
			/from\s+["'](?:@humanlayer\/|@orpc\/|bun:)/,
			'Production bundle has unresolved workspace imports',
		)
	}
	const state = join(temporary, 'state')
	await mkdir(state)
	const environment = {
		...process.env,
		XDG_CONFIG_HOME: join(temporary, 'config'),
		XDG_DATA_HOME: join(temporary, 'data'),
		XDG_STATE_HOME: state,
		XDG_CACHE_HOME: join(temporary, 'cache'),
		HUMANLAYER_RIPTIDE_HOME: join(temporary, 'credentials'),
		HUMANLAYER_TEST_RUNTIME: runtime,
		HUMANLAYER_TEST_STATE: state,
		HUMANLAYER_TEST_SPEC: join(app, 'test/headless'),
		HUMANLAYER_TEST_NODE: node,
		HUMANLAYER_TEST_FIXTURE: join(app, 'test/fixtures/protocol/overview.json'),
		HUMANLAYER_TEST_CONVERSATION: join(app, 'test/fixtures/protocol/conversation.json'),
		HUMANLAYER_TEST_REQUEST: join(app, 'test/fixtures/requests/pending.json'),
		HUMANLAYER_TEST_HOST: join(app, 'test/fixtures/protocol/host.json'),
		HUMANLAYER_TEST_DIFF: join(app, 'test/fixtures/diffs/captured.json'),
		HUMANLAYER_TEST_TELESCOPE: telescope,
		HUMANLAYER_TEST_PLENARY: plenary,
		HUMANLAYER_TEST_RENDER_MARKDOWN: renderer,
		HUMANLAYER_TEST_PARSERS: parsers,
	}
	const args = ['--headless', '-u', 'NONE', '-i', 'NONE', '-l', join(app, 'test/headless/run.lua')]
	for (const pass of suite === 'smoke'
		? [
				'smoke',
				'conversation-restore',
				'request-restore',
				'queue',
				'queue-restore',
				'launch',
				'launch-restore',
				'diff',
				'review',
				'review-restore',
				'artifact',
				'artifact-restore',
			]
		: ['headless', 'review-management']) {
		const result: SpawnSyncReturns<string> = spawnSync(nvim, args, {
			cwd: temporary,
			timeout: 30_000,
			encoding: 'utf8',
			env: {
				...environment,
				HUMANLAYER_TEST_SUITE: pass,
			},
		})
		process.stdout.write(result.stdout ?? '')
		process.stderr.write(result.stderr ?? '')
		assert.equal(result.status, 0, result.error?.message ?? 'Headless Neovim failed')
	}
	if (suite === 'headless') await concurrentDrafts(nvim, args, environment, temporary)
	if (suite === 'smoke') {
		const events = (await readFile(join(state, 'events'), 'utf8')).trim().split('\n')
		let children = 0
		let subscriptions = 0
		for (const event of events) {
			if (event.startsWith('start:')) children++
			if (event.startsWith('exit:')) children--
			if (event === 'subscribe') subscriptions++
			if (event === 'close') subscriptions--
			assert(children >= 0 && children <= 1, 'Exactly one owned child at a time')
			assert(subscriptions >= 0 && subscriptions <= 1, 'Exactly one overview follower at a time')
		}
		assert.equal(children, 0)
		assert.equal(subscriptions, 0)
		assert(events.filter((event) => event.startsWith('start:')).length >= 3)
		verifyConversation(events)
		await verifyRequests(events, state)
		const queueWrites = events.filter((event) => event.startsWith('queue-write:'))
		assert.equal(queueWrites.length, 3, 'Independent text, staged list, and lost-response text each dispatch once')
		assert.equal(new Set(queueWrites).size, 3, 'Restarts and lookup cannot replay queue writes')
		assert.equal(
			events.filter((event) => event.startsWith('queue-lookup:')).length,
			2,
			'List delivery and restored unknown text each reconcile by lookup only',
		)
		verifyLaunch(events)
		verifyReview(events)
		await verifyArtifactReview(events, state)
		assert.equal(events.filter((event) => event === 'diff-open:bodies').length, 5)
		assert.equal(events.filter((event) => event === 'diff-close:bodies').length, 5)
		assert.equal(events.filter((event) => event === 'respond:request-1:answer').length, 1)
		assert.equal(
			events.filter((event) => event === 'respond:request-lost:answer').length,
			1,
			'Uncertain responses cannot replay across recovery or a fresh editor',
		)
		await verifyOrchestration(nvim, args, environment, temporary)
		await verifyWorkspace(nvim, args, environment, temporary)
		await verifyPrivateEvidence(state)
	}
	completed = true
} finally {
	if (completed) await rm(temporary, { recursive: true, force: true })
	else
		process.stderr.write(
			`Private editor failure evidence retained at ${temporary}; inspect locally before removing it.\n`,
		)
}
