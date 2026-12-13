import assert from 'node:assert/strict'
import { mkdtemp, readFile, rm, stat, symlink, chmod, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { test } from 'node:test'

import { hash, reviewPath, snapshotStore } from '../../bridge/src/adapters/snapshots.ts'

export const identity = {
	environment: 'local',
	apiOrigin: 'http://localhost:1',
	syncOrigin: 'http://localhost:2',
	accountId: 'user',
	organizationId: 'org',
}
test('snapshots preserve exact bytes, private modes, isolated displays, and comparisons across bridge restart', async () => {
	const root = await mkdtemp(join(tmpdir(), 'nvim-snapshots-'))
	try {
		const first = await snapshotStore(root, identity, 'editor-one')
		const oldBody = '\ufeffold\r\nlast line',
			newBody = 'new\r\n'
		const comparison = await first.capture(
			{ taskId: 'task', repoId: 'repo', path: 'a.lua', versionId: 'version' },
			oldBody,
			newBody,
		)
		const display = await first.display(comparison, 'view')
		assert.equal(await readFile(display.oldPath, 'utf8'), oldBody)
		assert.equal(await readFile(display.newPath, 'utf8'), newBody)
		assert.equal((await stat(display.oldPath)).mode & 0o777, 0o600)
		assert.equal((await stat(dirname(display.oldPath))).mode & 0o777, 0o700)
		const restarted = await snapshotStore(root, identity, 'editor-one')
		assert.deepEqual(await restarted.restore(comparison.handle), comparison)
		assert.equal(await restarted.body(comparison.oldHash), oldBody)
		const second = await snapshotStore(root, identity, 'editor-two')
		assert.notEqual(dirname((await second.display(comparison, 'view')).oldPath), dirname(display.oldPath))
		const otherAccount = await snapshotStore(root, { ...identity, accountId: 'other' }, 'editor-one')
		await assert.rejects(otherAccount.restore(comparison.handle))
		await assert.rejects(first.restore('../escape'))
		await assert.rejects(first.body('not-a-hash'))
		const bodyPath = join(dirname(dirname(dirname(display.oldPath))), 'bodies', comparison.oldHash)
		assert.equal((await stat(bodyPath)).mode & 0o777, 0o600)
		await writeFile(bodyPath, 'corrupt')
		await assert.rejects(restarted.restore(comparison.handle))
	} finally {
		await rm(root, { recursive: true, force: true })
	}
})
test('snapshot storage rejects traversal, links, permissive bodies, and linked ancestors', async () => {
	for (const path of ['../secret', '/etc/passwd', 'a/../../b', 'C:/x', 'a\\b', 'x\0y', './a', 'a//b'])
		assert.throws(() => reviewPath(path))
	assert.equal(reviewPath('src/file with spaces.ts'), 'src/file with spaces.ts')
	const root = await mkdtemp(join(tmpdir(), 'nvim-snapshot-safety-'))
	try {
		const store = await snapshotStore(root, identity, 'one')
		const comparison = await store.capture({ taskId: 't', repoId: 'r', path: 'x', versionId: 'v' }, '', '\n')
		assert.notEqual(comparison.oldHash, comparison.newHash)
		assert.equal(comparison.oldHash, hash(''))
		const display = await store.display(comparison, 'view')
		const bodyPath = join(dirname(dirname(dirname(display.oldPath))), 'bodies', comparison.newHash)
		await chmod(bodyPath, 0o644)
		await assert.rejects(store.body(comparison.newHash))
		await rm(bodyPath)
		await writeFile(join(root, 'outside'), '\n', { mode: 0o600 })
		await symlink(join(root, 'outside'), bodyPath)
		await assert.rejects(store.body(comparison.newHash))
		await symlink(root, join(root, 'linked'))
		await assert.rejects(snapshotStore(join(root, 'linked'), identity, 'two'))
		await rm(join(root, 'humanlayer'), { recursive: true })
		await symlink(root, join(root, 'humanlayer'))
		await assert.rejects(snapshotStore(root, identity, 'three'))
	} finally {
		await rm(root, { recursive: true, force: true })
	}
})
