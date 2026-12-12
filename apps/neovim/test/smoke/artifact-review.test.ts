import assert from 'node:assert/strict'
import { readFile, readdir } from 'node:fs/promises'
import { join } from 'node:path'

export async function verifyArtifactReview(events: string[], state: string) {
	assert.equal(
		events.filter((event) => event === 'artifact-create:root').length,
		2,
		'Explicit root save plus one accepted response-loss save, never replayed',
	)
	assert.equal(events.filter((event) => event === 'artifact-create:reply').length, 1)
	assert.equal(events.filter((event) => event === 'artifact-send:session-1').length, 1)
	assert.equal(events.filter((event) => event === 'artifact-resolve:true').length, 1)
	assert.equal(events.filter((event) => event === 'artifact-resolve:false').length, 1)
	assert.equal(events.filter((event) => event === 'artifact-external').length, 1)
	const start = events.lastIndexOf('artifact-external')
	assert(!events.slice(start).some((event) => event.startsWith('session-open:') || event === 'diff-open:bodies'))
	async function inspect(directory: string) {
		for (const entry of await readdir(directory, { withFileTypes: true })) {
			const path = join(directory, entry.name)
			if (entry.isDirectory()) await inspect(path)
			else
				assert.doesNotMatch(
					await readFile(path, 'utf8'),
					/temporary-secret|viewer\.example/,
					'Signed links must not enter state or audit logs',
				)
		}
	}
	await inspect(state)
}
