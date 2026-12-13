import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdir, readFile } from 'node:fs/promises'
import { join } from 'node:path'

export async function verifyOrchestration(
	nvim: string,
	args: string[],
	environment: NodeJS.ProcessEnv,
	temporary: string,
) {
	const state = join(temporary, 'orchestration-state')
	await mkdir(state)
	for (const pass of ['orchestration', 'orchestration-restore']) {
		const result = spawnSync(nvim, args, {
			cwd: temporary,
			timeout: 35_000,
			encoding: 'utf8',
			env: {
				...environment,
				HUMANLAYER_TEST_SUITE: pass,
				HUMANLAYER_TEST_STATE: state,
				XDG_STATE_HOME: state,
			},
		})
		process.stdout.write(result.stdout ?? '')
		process.stderr.write(result.stderr ?? '')
		assert.equal(result.status, 0, result.error?.message ?? 'Orchestration acceptance failed')
	}
	const events = (await readFile(join(state, 'events'), 'utf8')).trim().split('\n')
	assert.equal(events.filter((event) => event.startsWith('create:')).length, 1)
	assert.equal(
		events.filter((event) => event.startsWith('send:send:You are')).length,
		1,
		'Starter initialization sends exactly once',
	)
	assert.equal(
		events.filter((event) => event === 'send:send:lose-response').length,
		1,
		'Unknown initialization is never replayed',
	)
	assert.equal(events.filter((event) => event === 'respond:orchestration-approval:answer').length, 1)
	assert.equal(events.filter((event) => event.startsWith('review-create:')).length, 1)
	assert.equal(events.filter((event) => event.startsWith('review-send:')).length, 1)
	assert.equal(events.filter((event) => event === 'review-resolve:true').length, 1)
	assert(events.findIndex((event) => event.startsWith('review-send:')) < events.indexOf('review-resolve:true'))
	const rows = JSON.parse(await readFile(join(state, 'review-comments.json'), 'utf8')) as {
		anchor_json: unknown
		is_resolved: boolean
	}[]
	assert(rows[0]?.anchor_json)
	assert.equal(rows[0]?.is_resolved, true)
}
