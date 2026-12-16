import assert from 'node:assert/strict'
import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'

import {
	parseTaskDiffFileRow,
	parseTaskDiffFileBaselineRow,
	parseTaskDiffFileVersionRow,
} from '@humanlayer/streams/diff'

import { searchSource } from '../../bridge/src/adapters/search.ts'
import { snapshotStore } from '../../bridge/src/adapters/snapshots.ts'
import { object } from '../../bridge/src/protocol.ts'
import type { ArtifactSource } from '../../bridge/src/services/artifacts.ts'
import type { DiffSource } from '../../bridge/src/services/diffs.ts'
import type { SearchQuery } from '../../bridge/src/services/search.ts'

test('production search authorizes before broader capture reads, retains rename sides, and refuses denied captures', async () => {
	const taskId = '019b2728-4000-7000-8000-000000000001'
	const root = await mkdtemp(join(tmpdir(), 'search-adapter-'))
	let allowed = false,
		reads = 0,
		missing = false,
		authorizations = 0
	const calls: string[] = []
	const server = createServer((request, response) => {
		assert.equal(request.headers.authorization, 'Bearer search-test-token')
		calls.push(request.url ?? '')
		request.resume()
		request.on('end', () => {
			response.setHeader('Content-Type', 'application/json')
			if (request.url?.endsWith('/sync/tasks')) {
				authorizations++
				response.end(JSON.stringify({ rows: allowed ? [{ id: taskId }] : [] }))
			} else if (request.url?.endsWith('/sessions/events/search')) {
				response.end(
					JSON.stringify({ hits: [], persistedIds: [], nextCursor: null, scanned: 0, coverage: 'complete' }),
				)
			} else {
				response.statusCode = 404
				response.end('{}')
			}
		})
	})
	await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))
	const address = server.address()
	assert(address && typeof address !== 'string')
	try {
		const config = {
			environment: 'local' as const,
			apiOrigin: `http://127.0.0.1:${address.port}`,
			syncOrigin: 'http://localhost:2',
		}
		const snapshots = await snapshotStore(root, { ...config, accountId: 'reader', organizationId: 'org' }, 'one')
		const fixture = object(
			JSON.parse(await readFile(new URL('../fixtures/diffs/captured.json', import.meta.url), 'utf8')),
		)
		const file = parseTaskDiffFileRow({ ...object(fixture.file), taskId })
		const baseline = parseTaskDiffFileBaselineRow({ ...object(fixture.baseline), taskId })
		const version = parseTaskDiffFileVersionRow({ ...object(fixture.version), taskId })
		const artifacts: ArtifactSource = {
			list: async () => {
				assert(allowed && authorizations > 0)
				reads++
				return [
					{ id: 'text', taskId, fileName: 'plan.md', contentType: 'text/markdown' },
					{ id: 'visual', taskId, fileName: 'image.png', contentType: 'image/png' },
				]
			},
			content: async (artifact) => {
				assert.equal(artifact.id, 'text')
				reads++
				return 'needle captured artifact'
			},
			versions: async () => ({ archived: [] }),
			external: async () => {
				throw new Error('No external reads during search')
			},
		}
		const diffs: DiffSource = {
			follow: async (_task, bodies, signal, publish) => {
				assert(allowed && authorizations > 0)
				reads++
				publish('versions', bodies ? (missing ? [] : [baseline, version]) : [file])
				assert(signal.aborted, 'Search closes each one-shot stream after its captured snapshot')
			},
		}
		const source = searchSource(
			config,
			async () => 'search-test-token',
			artifacts,
			diffs,
			() => snapshots,
		)
		const query: SearchQuery = {
			owner: 'adapter',
			generation: 1,
			taskId,
			scope: 'task',
			source: 'artifacts',
			text: 'needle',
			caseSensitive: true,
		}
		for (const kind of ['artifacts', 'code'] as const) {
			await assert.rejects(
				Array.fromAsync(source.captures({ ...query, source: kind }, new AbortController().signal)),
				/read this task/,
			)
		}
		assert.equal(reads, 0, 'Denied task cannot read metadata or broader body streams')
		allowed = true
		const artifactRows = await Array.fromAsync(source.captures(query, new AbortController().signal))
		assert.equal(artifactRows.filter((row) => 'unavailable' in row).length, 1)
		const capturedRows = await Array.fromAsync(
			source.captures({ ...query, source: 'code', scope: 'accessible' }, new AbortController().signal),
		)
		assert.equal(capturedRows.length, 2)
		for (const row of capturedRows) {
			assert('captureId' in row)
			const restored = await snapshots.restore(row.captureId)
			assert.equal(restored.prevPath, 'src/old.lua')
			assert.equal(restored.path, 'src/new.lua')
			assert.equal(row.content, row.side === 'old' ? baseline.content : version.content)
		}
		missing = true
		const omitted = await Array.fromAsync(
			source.captures({ ...query, source: 'code' }, new AbortController().signal),
		)
		assert.equal(omitted.length, 1)
		assert('unavailable' in omitted[0])
		await source.saved({ text: 'needle', caseSensitive: false }, new AbortController().signal)
		assert(
			calls.every((path) => /\/sync\/tasks$|\/sessions\/events\/search$/.test(path)),
			'Search uses only read APIs',
		)
	} finally {
		await new Promise<void>((resolve, reject) => server.close((error) => (error ? reject(error) : resolve())))
		await rm(root, { recursive: true, force: true })
	}
})
