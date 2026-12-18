import assert from 'node:assert/strict'
import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { setTimeout } from 'node:timers/promises'

import {
	diffSource,
	materializeDiff,
	type BodyRow,
	type DiffProtocol,
	type FileRow,
} from '../../bridge/src/adapters/diff-streams.ts'
import { hash, snapshotStore, type Comparison } from '../../bridge/src/adapters/snapshots.ts'
import { createDiffs } from '../../bridge/src/services/diffs.ts'

const fixture = JSON.parse(await readFile(new URL('../fixtures/diffs/captured.json', import.meta.url), 'utf8')) as {
	file: FileRow
	baseline: BodyRow
	version: BodyRow
}
const identity = {
	environment: 'local',
	apiOrigin: 'http://localhost:1',
	syncOrigin: 'http://localhost:2',
	accountId: 'user',
	organizationId: 'org',
}
async function until(condition: () => boolean) {
	for (let count = 0; count < 100; count++) {
		if (condition()) return
		await setTimeout(10)
	}
	assert.fail('Diff event timed out')
}
test('metadata-only interest, rename/multiple repositories, complete-pair retention, omissions, rebuild, and close ownership', async () => {
	const root = await mkdtemp(join(tmpdir(), 'nvim-diffs-'))
	const snapshots = await snapshotStore(root, identity, 'editor')
	const followers = new Map<
		boolean,
		{ signal: AbortSignal; publish: (protocol: DiffProtocol, rows: (FileRow | BodyRow)[]) => void }
	>()
	const events: { seq: number; generation: string; availability: string; comparison?: Comparison }[] = []
	const service = createDiffs(
		{
			async follow(_id, bodies, signal, publish) {
				followers.set(bodies, { signal, publish })
			},
		},
		() => snapshots,
		(event) => events.push(event as (typeof events)[number]),
	)
	try {
		const subscription = service.subscribe({ taskId: 'task' })
		await until(() => followers.has(false))
		assert.equal(followers.has(true), false)
		const files = followers.get(false)!,
			bodies = () => followers.get(true)!
		files.publish('versions', [
			fixture.file,
			{ ...fixture.file, id: 'other', repoId: 'other' as FileRow['repoId'] },
		])
		service.open({ taskId: 'task', repoId: 'repo', path: 'src/new.lua', viewId: 'view' })
		await until(() => followers.has(true))
		bodies().publish('versions', [fixture.baseline, fixture.version])
		await until(() => events.some((event) => event.availability === 'ready'))
		const first = events.findLast((event) => event.availability === 'ready')!.comparison!
		assert.equal(first.prevPath, 'src/old.lua')
		const displayed = await service.display({ taskId: 'task', viewId: 'view', handle: first.handle })
		assert.equal(await readFile(displayed.oldPath, 'utf8'), fixture.baseline.content)
		files.publish('versions', [{ ...fixture.file, versionId: 'next-version' as FileRow['versionId'] }])
		await until(() => events.at(-1)?.availability === 'waiting')
		assert.equal(
			events.at(-1)?.comparison?.handle,
			first.handle,
			'Incomplete updates keep previous complete comparison',
		)
		bodies().publish('versions', [
			{ ...fixture.baseline, content: 'new baseline' },
			{ ...fixture.version, id: 'next-version', content: 'next' },
		])
		await until(() => events.at(-1)?.availability === 'ready' && events.at(-1)?.comparison?.handle !== first.handle)
		assert.equal(
			await snapshots.body(first.oldHash),
			fixture.baseline.content,
			'A changed baseline cannot rewrite captured bodies',
		)
		bodies().publish('versions', [
			{ ...fixture.baseline, content: null, omittedReason: 'too_large' },
			fixture.version,
		])
		await until(() => events.at(-1)?.availability === 'too-large')
		files.publish('versions', [{ ...fixture.file, binary: true }])
		await until(() => events.at(-1)?.availability === 'binary')
		files.publish('update-required', [fixture.file])
		await until(() => events.at(-1)?.availability === 'update-required')
		files.publish('none', [])
		await until(() => events.at(-1)?.availability === 'none')
		for (const changeType of ['added', 'deleted'] as const) {
			files.publish('versions', [{ ...fixture.file, changeType }])
			bodies().publish('versions', [
				{ ...fixture.baseline, content: changeType === 'added' ? null : 'old' },
				{ ...fixture.version, content: changeType === 'deleted' ? null : 'new' },
			])
			await until(
				() =>
					events.at(-1)?.availability === 'ready' &&
					events.at(-1)?.comparison?.oldHash === hash(changeType === 'added' ? '' : 'old') &&
					events.at(-1)?.comparison?.newHash === hash(changeType === 'deleted' ? '' : 'new'),
			)
			const comparison = events.at(-1)!.comparison!
			assert.equal(await snapshots.body(changeType === 'added' ? comparison.oldHash : comparison.newHash), '')
		}
		assert(events.every((event, index) => event.seq === index + 1 && event.generation === subscription.generation))
		service.closeView({ taskId: 'task', viewId: 'view' })
		assert(bodies().signal.aborted)
		assert(!files.signal.aborted)
		service.close({ taskId: 'task' })
		assert(files.signal.aborted)
	} finally {
		await service.closeAll()
		await rm(root, { recursive: true, force: true })
	}
})
test('durable state messages validate identities, partial replacement, deletes, reset, and traversal', () => {
	const rows = new Map<string, FileRow | BodyRow>()
	const message = (value: unknown, operation = 'insert') => ({
		key: fixture.file.id,
		type: 'task-diff-file',
		headers: { operation },
		value,
	})
	materializeDiff([message(fixture.file)], rows, 'task', false)
	assert.equal(rows.size, 1)
	materializeDiff([message({ ...fixture.file, additions: 8 }, 'update')], rows, 'task', false)
	assert.equal((rows.values().next().value as FileRow).additions, 8)
	materializeDiff([message(null, 'delete')], rows, 'task', false)
	assert.equal(rows.size, 0)
	materializeDiff([message(fixture.file), { headers: { control: 'reset' } }], rows, 'task', false)
	assert.equal(rows.size, 0)
	assert.throws(() => materializeDiff([message({ ...fixture.file, path: '../escape' })], rows, 'task', false))
	assert.throws(() => materializeDiff([message({ ...fixture.file, taskId: 'other' })], rows, 'task', false))
	assert.throws(() => materializeDiff([message({ id: fixture.file.id }, 'update')], rows, 'task', false))
})
test('production stream adapter authenticates probes/offset reads, recovers rebuilds, and never reads bodies for metadata', async () => {
	const controller = new AbortController(),
		paths: string[] = []
	let reads = 0,
		publishes = 0
	const fetcher = (async (input: string | URL | Request, init?: RequestInit) => {
		const url = new URL(String(input))
		paths.push(url.pathname)
		assert.equal(new Headers(init?.headers).get('Authorization'), 'Bearer test-token')
		if (init?.method === 'HEAD')
			return new Response(null, {
				status: url.pathname.endsWith('diff-patches') ? 404 : 200,
				headers: { 'Content-Type': 'application/json', 'Stream-Next-Offset': '0' },
			})
		reads++
		if (reads === 2) return new Response(null, { status: 410 })
		if (reads === 3) assert.equal(url.searchParams.get('offset'), '-1', 'Rebuild restarts from the beginning')
		return new Response(
			JSON.stringify([
				{ type: 'task-diff-file', key: fixture.file.id, value: fixture.file, headers: { operation: 'insert' } },
			]),
			{
				headers: {
					'Content-Type': 'application/json',
					'Stream-Next-Offset': String(reads),
					'Stream-Up-To-Date': 'true',
				},
			},
		)
	}) as typeof fetch
	const source = diffSource({ ...identity, environment: 'local' }, async () => 'test-token', 'org', fetcher)
	await assert.rejects(
		source.follow('task', false, controller.signal, (protocol, rows) => {
			publishes++
			if (publishes === 2) assert.equal(protocol, 'none')
			else assert.equal(rows.length, 1)
			if (publishes === 3) controller.abort()
		}),
		{ name: 'AbortError' },
	)
	assert.equal(reads, 3)
	assert(paths.every((path) => path.startsWith('/v2/streams/organizations/org/tasks/task/')))
})
test('same path in two repositories produces distinct bodies and handles; obsolete followers cannot publish', async () => {
	const root = await mkdtemp(join(tmpdir(), 'nvim-diff-repositories-'))
	const snapshots = await snapshotStore(root, identity, 'editor')
	const otherFile = {
		...fixture.file,
		repoId: 'second' as FileRow['repoId'],
		versionId: 'second-version' as FileRow['versionId'],
	}
	const otherBase = {
		...fixture.baseline,
		repoId: otherFile.repoId,
		fileKey: 'second:src/old.lua',
		id: 'second:src/old.lua',
		content: 'second base',
	}
	const otherVersion = {
		...fixture.version,
		repoId: otherFile.repoId,
		fileKey: otherBase.fileKey,
		id: 'second-version',
		content: 'second version',
	}
	const events: { availability: string; viewId?: string; comparison?: Comparison }[] = []
	let latePublish: (() => void) | undefined
	const service = createDiffs(
		{
			async follow(_id, bodies, _signal, publish) {
				publish(
					'versions',
					bodies ? [fixture.baseline, fixture.version, otherBase, otherVersion] : [fixture.file, otherFile],
				)
				if (!bodies) latePublish = () => publish('none', [])
			},
		},
		() => snapshots,
		(event) => events.push(event as (typeof events)[number]),
	)
	try {
		service.subscribe({ taskId: 'task' })
		await until(() => latePublish !== undefined)
		service.open({ taskId: 'task', repoId: 'repo', path: fixture.file.path, viewId: 'first' })
		service.open({ taskId: 'task', repoId: 'second', path: fixture.file.path, viewId: 'second' })
		await until(() => events.some((event) => event.viewId === 'second' && event.availability === 'ready'))
		const first = events.findLast(
			(event) => event.viewId === 'first' && event.availability === 'ready',
		)!.comparison!
		const second = events.findLast(
			(event) => event.viewId === 'second' && event.availability === 'ready',
		)!.comparison!
		assert.notEqual(first.handle, second.handle)
		assert.equal(await snapshots.body(first.newHash), fixture.version.content)
		assert.equal(await snapshots.body(second.newHash), 'second version')
		service.closeAll()
		await setTimeout(20)
		const count = events.length
		latePublish?.()
		await setTimeout(20)
		assert.equal(events.length, count)
	} finally {
		await service.closeAll()
		await rm(root, { recursive: true, force: true })
	}
})
test('missing streams and patch-only streams remain distinct from failed authenticated probes', async () => {
	for (const expected of ['none', 'update-required', 'error'] as const) {
		const controller = new AbortController()
		let result: DiffProtocol | undefined,
			gets = 0
		const fetcher = (async (input: string | URL | Request, init?: RequestInit) => {
			if (expected === 'error') return new Response(null, { status: 403 })
			if (init?.method !== 'HEAD') gets++
			return new Response(null, {
				status: expected === 'update-required' && String(input).endsWith('diff-patches') ? 200 : 404,
			})
		}) as typeof fetch
		const source = diffSource({ ...identity, environment: 'local' }, async () => 'token', 'org', fetcher)
		await assert.rejects(
			source.follow('task', true, controller.signal, (protocol) => {
				result = protocol
				controller.abort()
			}),
		)
		assert.equal(result, expected === 'error' ? undefined : expected)
		assert.equal(gets, 0, 'Unavailable body protocols cannot fetch patch text or invent a filesystem fallback')
	}
})
test('a failed metadata or body follower cannot become current again from the other follower updates', async () => {
	for (const failedBodies of [false, true]) {
		const root = await mkdtemp(join(tmpdir(), 'nvim-diff-errors-'))
		const snapshots = await snapshotStore(root, identity, 'editor')
		const failures = new Map<boolean, (error: Error) => void>()
		const publishers = new Map<boolean, () => void>()
		const events: { kind: string; availability: string }[] = []
		const service = createDiffs(
			{
				async follow(_id, bodies, signal, publish) {
					const update = () =>
						publish('versions', bodies ? [fixture.baseline, fixture.version] : [fixture.file])
					publishers.set(bodies, update)
					update()
					await new Promise<void>((resolve, reject) => {
						failures.set(bodies, reject)
						signal.addEventListener('abort', () => resolve(), { once: true })
					})
				},
			},
			() => snapshots,
			(event) => events.push(event as (typeof events)[number]),
		)
		try {
			service.subscribe({ taskId: 'task' })
			await until(() => failures.has(false))
			service.open({ taskId: 'task', repoId: 'repo', path: fixture.file.path, viewId: 'view' })
			await until(() => events.at(-1)?.availability === 'ready')
			failures.get(failedBodies)!(new Error('Lost stream'))
			await until(() => events.at(-1)?.availability === 'error')
			const count = events.length
			publishers.get(!failedBodies)!()
			await setTimeout(30)
			assert(events.length > count)
			assert(events.slice(count).every((event) => event.kind === 'unavailable' && event.availability === 'error'))
		} finally {
			await service.closeAll()
			await rm(root, { recursive: true, force: true })
		}
	}
})
test('close drains an in-flight capture before private storage cleanup and cancels queued captures', async () => {
	const root = await mkdtemp(join(tmpdir(), 'nvim-diff-close-'))
	const snapshots = await snapshotStore(root, identity, 'editor')
	let release!: () => void
	const paused = new Promise<void>((resolve) => {
		release = resolve
	})
	let captures = 0
	const events: unknown[] = []
	const service = createDiffs(
		{
			async follow(_task, bodies, _signal, publish) {
				publish('versions', bodies ? [fixture.baseline, fixture.version] : [fixture.file])
			},
		},
		() => ({
			...snapshots,
			async capture(...args) {
				captures++
				await paused
				return snapshots.capture(...args)
			},
		}),
		(event) => events.push(event),
	)
	try {
		service.subscribe({ taskId: 'task' })
		await setTimeout(0)
		service.open({ taskId: 'task', repoId: fixture.file.repoId, path: fixture.file.path, viewId: 'view' })
		await until(() => captures === 1)
		const count = events.length
		let drained = false
		const closing = service.closeAll().then(() => {
			drained = true
		})
		await setTimeout(0)
		assert.equal(drained, false, 'Shutdown must wait for snapshot IO already in progress')
		release()
		await closing
		assert.equal(captures, 1, 'Aborted queued refreshes must not create more snapshots')
		assert.equal(events.length, count, 'A closed follower cannot publish its late capture')
	} finally {
		release()
		await service.closeAll()
		await rm(root, { recursive: true, force: true })
	}
})
