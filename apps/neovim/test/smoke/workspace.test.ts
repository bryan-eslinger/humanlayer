import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdir, readFile, readdir } from 'node:fs/promises'
import { join } from 'node:path'

export async function verifyPrivateEvidence(directory: string) {
	for (const entry of await readdir(directory, { withFileTypes: true })) {
		const path = join(directory, entry.name)
		if (entry.isDirectory()) await verifyPrivateEvidence(path)
		else if (entry.isFile()) {
			const content = await readFile(path, 'utf8')
			assert.doesNotMatch(
				content,
				/temporary-secret|Bearer test-token|"(?:access_token|refresh_token)"\s*:/,
				`Sensitive fixture metadata leaked into ${entry.name}`,
			)
			assert.doesNotMatch(
				content,
				/https?:[^\s"<>]*[?&](?:x-amz-signature|x-goog-signature|signature|access_token|refresh_token)=/i,
				`Signed or credential URL leaked into ${entry.name}`,
			)
		}
	}
}

export async function verifyWorkspace(nvim: string, args: string[], environment: NodeJS.ProcessEnv, temporary: string) {
	const state = join(temporary, 'workspace-state')
	await mkdir(state, { mode: 0o700 })
	for (const pass of ['journey', 'journey-restore']) {
		const result = spawnSync(nvim, args, {
			cwd: temporary,
			encoding: 'utf8',
			timeout: 30_000,
			env: { ...environment, XDG_STATE_HOME: state, HUMANLAYER_TEST_STATE: state, HUMANLAYER_TEST_SUITE: pass },
		})
		process.stdout.write(result.stdout ?? '')
		process.stderr.write(result.stderr ?? '')
		assert.equal(result.status, 0, result.error?.message ?? `Installed ${pass} failed`)
	}
	const events = (await readFile(join(state, 'events'), 'utf8')).trim().split('\n')
	assert.equal(events.filter((event) => event.startsWith('create:')).length, 1, 'Freeform task launches only once')
	assert.equal(
		events.filter((event) => event.startsWith('workflow-create:')).length,
		2,
		'Directory/project research-to-PRD sessions never replay',
	)
	assert.equal(
		events.filter((event) => event.startsWith('send:')).length,
		1,
		'Unknown sends, identity changes, and editor restart never resend',
	)
	assert.equal(events.filter((event) => event === 'artifact-send:session-1').length, 1)
	assert.equal(events.filter((event) => event.startsWith('artifact-create:')).length, 1)
	assert.equal(events.filter((event) => event.startsWith('artifact-resolve:')).length, 0)
	assert(events.includes('search:task:artifacts'))
	const threads = JSON.parse(await readFile(join(state, 'artifact-comments.json'), 'utf8'))
	assert.equal(threads.length, 1)
	assert.equal(threads[0].quote, 'Captured text')
	assert.equal(threads[0].resolved, false)
	await verifyPrivateEvidence(state)
}
