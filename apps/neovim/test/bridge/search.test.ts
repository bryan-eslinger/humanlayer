import assert from 'node:assert/strict'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'

import { literalMatches } from '@humanlayer/riptide-api-contract/lib/content-search'

import { snapshotStore } from '../../bridge/src/adapters/snapshots.ts'
import type { SemanticEvent } from '../../bridge/src/protocol.ts'
import { createSearch, type SearchSource, type SearchQuery } from '../../bridge/src/services/search.ts'

const taskId = '019b2728-4000-7000-8000-000000000001'
const query: SearchQuery = {
	owner: 'picker',
	generation: 1,
	text: 'needle',
	caseSensitive: false,
	scope: 'task',
	taskId,
	source: 'conversation',
}
const empty = { hits: [], persistedIds: [], nextCursor: null, coverage: 'complete' as const, scanned: 0 }
const source = (): SearchSource => ({
	saved: async () => empty,
	authorize: async () => {},
	sessionTask: async () => ({ taskId }),
	captures: async function* () {},
})
const identity = {
	accountId: 'reader',
	organizationId: 'org',
	environment: 'local',
	apiOrigin: 'http://localhost',
	syncOrigin: 'http://localhost:2',
}

test('shared literal matcher preserves original Unicode bytes, multiline locations and Unicode simple folding', () => {
	const content = '\u{1f600} \u00c9CHO\n\u212a \u03a3\u03c2\u03c3 \u00df \u0130 e\u0301 \u00e9 %_\\ [x].*'
	for (const [text, expected] of [
		['\u00e9cho', '\u00c9CHO'],
		['k', '\u212a'],
		['\u03c3', '\u03a3'],
		['%_\\', '%_\\'],
		['[x].*', '[x].*'],
		['\u00c9CHO\n\u212a', '\u00c9CHO\n\u212a'],
	]) {
		const match = literalMatches({ content, text, caseSensitive: false }).hits[0]
		assert(match)
		assert.equal(Buffer.from(content).subarray(match.startByte, match.endByte).toString(), expected)
	}
	assert.equal(literalMatches({ content, text: 'ss', caseSensitive: false }).hits.length, 0)
	assert.equal(literalMatches({ content: '\u0130', text: 'i', caseSensitive: false }).hits.length, 0)
	assert.equal(literalMatches({ content: 'e\u0301', text: '\u00e9', caseSensitive: false }).hits.length, 0)
	assert.equal(literalMatches({ content, text: '', caseSensitive: false }).hits.length, 0)
	assert.equal(literalMatches({ content: 'a\na', text: 'a', caseSensitive: true }).hits[1].line, 2)
})

test('search cancels superseded requests and close, suppressing a late ignored-abort response', async () => {
	const root = await mkdtemp(join(tmpdir(), 'search-cancel-'))
	try {
		const snapshots = await snapshotStore(root, identity, 'one')
		const started = Promise.withResolvers<void>(),
			release = Promise.withResolvers<void>(),
			completed = Promise.withResolvers<void>()
		const signals: AbortSignal[] = [],
			events: { generation: number; coverage: string }[] = []
		const input = source()
		input.saved = async (_query, signal) => {
			signals.push(signal)
			started.resolve()
			await release.promise
			return empty
		}
		const search = createSearch(
			input,
			() => snapshots,
			() => [],
			(event) => {
				const parsed = event as { generation: number; coverage: string }
				events.push(parsed)
				if (parsed.generation === 2 && parsed.coverage === 'complete') completed.resolve()
			},
		)
		search.start(query)
		await started.promise
		search.start({ ...query, generation: 2, text: '' })
		await completed.promise
		assert(signals[0].aborted)
		const count = events.length
		release.resolve()
		await new Promise(setImmediate)
		assert.equal(events.length, count)
		const restarted = Promise.withResolvers<void>(),
			stopped = Promise.withResolvers<void>()
		input.saved = async (_query, signal) => {
			signals.push(signal)
			restarted.resolve()
			await stopped.promise
			return empty
		}
		search.start({ ...query, generation: 3 })
		await restarted.promise
		search.cancel({ owner: query.owner })
		assert(signals.at(-1)?.aborted)
		stopped.resolve()
		await new Promise(setImmediate)
		search.clear()
	} finally {
		await rm(root, { recursive: true, force: true })
	}
})

test('saved paging, live handoff identity and unavailable captures retain explicit coverage and exact capture bytes', async () => {
	const root = await mkdtemp(join(tmpdir(), 'search-captures-'))
	try {
		const snapshots = await snapshotStore(root, identity, 'one'),
			input = source()
		const events: { hits: { origin: string; target: { eventId?: string } }[]; coverage: string; detail: string }[] =
			[]
		let done = Promise.withResolvers<void>(),
			denied = false
		input.authorize = async () => {
			if (denied) throw new Error('Access revoked')
		}
		input.saved = async (request) =>
			request.cursor
				? { ...empty, persistedIds: ['handoff'] }
				: { ...empty, nextCursor: '019b2728-4000-7000-8000-000000000002' }
		const live: SemanticEvent[] = ['handoff', 'live'].map((id) => ({
			id,
			order: 1,
			kind: 'message',
			role: 'assistant',
			state: 'partial',
			parentToolUseId: null,
			text: 'needle live',
		}))
		const search = createSearch(
			input,
			() => snapshots,
			() => live.map((event) => ({ sessionId: 'session', event })),
			(event) => {
				const row = event as (typeof events)[number]
				events.push(row)
				if (row.coverage !== 'loading') done.resolve()
			},
		)
		search.start(query)
		await done.promise
		assert.deepEqual(
			events.flatMap((event) => event.hits).map((hit) => hit.target.eventId),
			['live'],
		)
		const raw = '\uFEFF\u{1f600}\r\nneedle \u00c9cho',
			artifact = await snapshots.captureArtifact({ taskId, artifactId: 'artifact', fileName: 'plan.md' }, raw)
		const diff = await snapshots.capture(
			{ taskId, repoId: 'repo', path: 'file.ts', versionId: 'v1' },
			'old needle',
			'new\nneedle',
		)
		input.captures = async function* () {
			yield { kind: 'artifact', taskId, captureId: artifact.handle, label: 'plan.md', content: raw }
			yield { unavailable: 'expired body' }
			yield {
				kind: 'diff',
				taskId,
				captureId: diff.handle,
				label: 'file.ts',
				content: 'new\nneedle',
				side: 'new',
			}
		}
		done = Promise.withResolvers<void>()
		events.length = 0
		search.start({ ...query, generation: 2, source: 'artifacts' })
		await done.promise
		assert.equal(events.at(-1)?.coverage, 'partial')
		const captured = await search.open({
			kind: 'artifact',
			taskId,
			captureId: artifact.handle,
			startByte: Buffer.byteLength('\uFEFF\u{1f600}\r\n'),
		})
		assert(
			'content' in captured &&
				captured.content === '\u{1f600}\nneedle \u00c9cho' &&
				captured.displayByte === Buffer.byteLength('\u{1f600}\n'),
		)
		const newline = await search.open({
			kind: 'artifact',
			taskId,
			captureId: artifact.handle,
			startByte: Buffer.byteLength('\uFEFF\u{1f600}\r'),
		})
		assert(
			'displayByte' in newline && newline.displayByte === Buffer.byteLength('\u{1f600}'),
			'A raw LF inside CRLF maps to the displayed newline, not the following line',
		)
		await assert.rejects(
			search.open({ kind: 'artifact', taskId, captureId: artifact.handle, startByte: 4 }),
			/locate/,
		)
		await assert.rejects(
			search.open({ kind: 'artifact', taskId: 'other-task', captureId: artifact.handle, startByte: 0 }),
			/match/,
		)
		const opened = await search.open({ kind: 'diff', taskId, captureId: diff.handle })
		assert('oldPath' in opened)
		await snapshots.captureArtifact({ taskId, artifactId: 'artifact', fileName: 'plan.md' }, 'advanced')
		assert.equal((await snapshots.restoreArtifact(artifact.handle)).content, raw)
		denied = true
		await assert.rejects(
			search.open({ kind: 'artifact', taskId, captureId: artifact.handle, startByte: 0 }),
			/revoked/,
		)
		search.clear()
	} finally {
		await rm(root, { recursive: true, force: true })
	}
})
