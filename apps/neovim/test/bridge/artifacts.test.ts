import assert from 'node:assert/strict'
import { mkdtemp, rm, readdir, readFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'

import { artifactCommentSource } from '../../bridge/src/adapters/artifact-comments.ts'
import { artifactSource, safeArtifactUrl } from '../../bridge/src/adapters/artifacts.ts'
import { snapshotStore } from '../../bridge/src/adapters/snapshots.ts'
import {
	createArtifacts,
	type ArtifactThread,
	type ArtifactSource,
	type ArtifactCommentSource,
} from '../../bridge/src/services/artifacts.ts'
import { createReviews, type ReviewSource } from '../../bridge/src/services/reviews.ts'

test('artifact captures, archived IDs, frozen selections, unknown saves and prepared review reuse survive recovery', async () => {
	const root = await mkdtemp(join(tmpdir(), 'artifact-test-'))
	const identity = {
		accountId: 'user',
		organizationId: 'org',
		environment: 'local',
		apiOrigin: 'http://localhost',
		syncOrigin: 'http://localhost:2',
	}
	let snapshots = await snapshotStore(root, identity, 'editor')
	let content = 'first\nselected\nlast',
		fail = false,
		lose = false
	const calls: string[] = [],
		rows: ArtifactThread[] = [],
		events: unknown[] = []
	const metadata = { id: 'artifact', taskId: 'task', fileName: 'plan.md', contentType: 'text/markdown' }
	const source: ArtifactSource = {
		list: async () => [metadata],
		content: async (_artifact, version) => {
			calls.push(version ?? 'latest')
			if (fail) throw new Error('Download failed')
			return version ? 'archived' : content
		},
		versions: async () => ({ archived: [{ id: 'real-version', label: 'Version 1' }] }),
		external: async () => 'https://storage.example/visual?signature=secret',
	}
	const comments: ArtifactCommentSource = {
		list: async () => rows,
		create: async (input) => {
			calls.push('create')
			rows.push({
				id: input.id,
				artifactId: input.artifactId,
				fileName: 'plan.md',
				rootId: input.replyToCommentId ?? null,
				text: input.contentText,
				quote: input.commentedUponBlockText ?? null,
				previous: input.previousBlockText ?? null,
				next: input.nextBlockText ?? null,
				resolved: false,
				deleted: false,
				author: 'user',
			})
			if (lose) throw new Error('Accepted before loss')
		},
		resolve: async (input) => {
			calls.push(`resolve:${input.isResolved}`)
			const row = rows.find((row) => row.id === input.commentId)
			if (row) row.resolved = input.isResolved
		},
	}
	const diff: ReviewSource = {
		list: async () => [],
		create: async () => {
			throw new Error('Wrong API')
		},
		reply: async () => {
			throw new Error('Wrong API')
		},
		resolve: async () => {
			throw new Error('Wrong API')
		},
		recipients: async (taskId) => [
			{ id: 'recipient', taskId, name: 'Busy', status: 'running', activity: 10, eligible: true },
		],
		send: async () => {
			calls.push('send')
			return { kind: 'queued' }
		},
	}
	const artifacts = createArtifacts(
		source,
		comments,
		() => snapshots,
		(event) => events.push(event),
	)
	let reviews = createReviews(
		diff,
		() => snapshots,
		() => {},
		artifacts,
	)
	try {
		assert.deepEqual(await artifacts.resolvePath({ taskId: 'task', fileName: 'plan.md' }), {
			taskId: 'task',
			artifactId: 'artifact',
		})
		await assert.rejects(artifacts.resolvePath({ taskId: 'other', fileName: 'plan.md' }))
		await assert.rejects(artifacts.resolvePath({ taskId: 'task', fileName: 'missing.md' }))
		await assert.rejects(artifacts.open({ taskId: 'task', artifactId: 'missing' }), /find this artifact/)
		await assert.rejects(
			artifacts.open({ taskId: 'task', artifactId: 'artifact', versionId: 'latest' }),
			/existing archived/,
		)
		const old = await artifacts.open({ taskId: 'task', artifactId: 'artifact', versionId: 'real-version' })
		assert('content' in old && old.content === 'archived')
		const opened = await artifacts.open({ taskId: 'task', artifactId: 'artifact' })
		assert('handle' in opened)
		const draft = await artifacts.freeze({ handle: opened.handle, start: 6, end: 14 })
		assert.match(draft.id, /^[\da-f-]{14}7/)
		content = 'new version without the selected quote'
		await artifacts.open({ taskId: 'task', artifactId: 'artifact' })
		lose = true
		assert.equal((await reviews.saveComment({ draft, text: 'Frozen feedback' })).outcome, 'unknown')
		assert.equal((await reviews.saveComment({ draft, text: 'Frozen feedback' })).outcome, 'unknown')
		assert.equal(rows[0].quote, 'selected')
		assert.deepEqual(
			calls.filter((call) => call === 'create' || call === 'send'),
			['create'],
		)
		reviews.clear()
		snapshots = await snapshotStore(root, identity, 'fresh-editor')
		reviews = createReviews(
			diff,
			() => snapshots,
			() => {},
			artifacts,
		)
		fail = true
		assert.equal((await artifacts.restore(draft)).content, 'first\nselected\nlast')
		assert.equal((await reviews.reconcile({ draft, text: 'Frozen feedback' })).outcome, 'saved')
		assert.equal((await reviews.reconcile({ draft, text: 'Different' })).outcome, 'unknown')
		await assert.rejects(artifacts.open({ taskId: 'task', artifactId: 'artifact' }))
		lose = false
		const reply = await reviews.beginReply({ taskId: 'task', rootId: draft.id })
		assert.equal(reply.artifactId, 'artifact')
		await reviews.saveComment({ draft: reply, text: 'User reply' })
		assert.equal(rows[1].rootId, draft.id)
		const preview = await reviews.prepareDelivery({ taskId: 'task' })
		assert.match(preview.text, /Frozen feedback/)
		assert.match(preview.text, /> \| selected/)
		assert.match(preview.text, /User reply/)
		rows[0].text = 'Edited after preview'
		await Promise.all([
			reviews.sendPrepared({ preparationId: preview.preparationId }),
			reviews.sendPrepared({ preparationId: preview.preparationId }),
		])
		assert.equal(calls.filter((call) => call === 'send').length, 1)
		assert.equal(rows[0].resolved, false)
		await reviews.resolve({ taskId: 'task', commentId: draft.id, resolved: true })
		await reviews.resolve({ taskId: 'task', commentId: draft.id, resolved: false })
		assert.deepEqual(
			calls.filter((call) => call.startsWith('resolve:')),
			['resolve:true', 'resolve:false'],
		)
		const subscription = artifacts.subscribe({ taskId: 'task' })
		await new Promise((resolve) => setTimeout(resolve, 30))
		assert.equal((events[0] as { subscriptionId: string }).subscriptionId, subscription.subscriptionId)
		artifacts.close({ taskId: 'task' })
		assert.equal(
			(await artifacts.matches({ handle: opened.handle }))[0].placement,
			'Exact quoted text match; raw text is not a web block anchor',
		)
		await artifacts.external({ taskId: 'task', artifactId: 'artifact' })
		async function inspect(directory: string) {
			for (const entry of await readdir(directory, { withFileTypes: true })) {
				const path = join(directory, entry.name)
				if (entry.isDirectory()) await inspect(path)
				else assert.doesNotMatch(await readFile(path, 'utf8'), /signature=secret|storage\.example/)
			}
		}
		await inspect(root)
	} finally {
		reviews.clear()
		artifacts.clear()
		await rm(root, { recursive: true, force: true })
	}
})

test('production artifact adapters scope metadata, refresh expired downloads, and never leak credentials or create shares', async () => {
	const original = globalThis.fetch,
		calls: { path: string; body?: Record<string, unknown> }[] = []
	let downloads = 0,
		links = 0,
		failDownload = false
	globalThis.fetch = (async (request: RequestInfo | URL, init?: RequestInit) => {
		const req = new Request(request, init),
			url = new URL(req.url)
		if (url.hostname === 'storage.example') {
			assert.equal(req.headers.get('Authorization'), null)
			downloads++
			if (failDownload) return new Response('failed', { status: 500 })
			return new Response(downloads === 1 ? 'expired' : 'downloaded text', {
				status: downloads === 1 ? 403 : 200,
			})
		}
		assert.equal(req.headers.get('Authorization'), 'Bearer private-token')
		const body = JSON.parse(await req.text()) as Record<string, unknown>
		calls.push({ path: url.pathname, body })
		if (url.pathname.endsWith('/sync/v2/artifactsMetadata'))
			return Response.json({
				rows: [
					{ id: 'artifact', task_id: 'task', file_name: 'plan.md', is_deleted: false },
					{ task_id: 'task', file_name: 'missing.md' },
					{ id: 'other', task_id: 'other', file_name: 'wrong.md' },
				],
			})
		if (url.pathname.endsWith('/artifacts/get')) {
			links++
			return Response.json(
				body.fileName === 'inline.txt'
					? { storageType: 'postgres', content: 'inline text', contentHash: 'backend-hash' }
					: {
							storageType: 's3',
							contentHash: 'backend-hash',
							downloadUrl: `https://storage.example/file?signature=${links}`,
						},
			)
		}
		if (url.pathname.endsWith('/artifacts/versions/get')) return Response.json({ content: 'archived text' })
		if (url.pathname.endsWith('/comments/create')) throw new Error('Response lost')
		if (url.pathname.endsWith('/comments/resolve')) return Response.json({ success: true })
		if (url.pathname.endsWith('/sync/v2/artifactComments'))
			return Response.json({
				rows: [
					{
						id: 'comment',
						artifact_id: 'artifact',
						task_id: 'task',
						content_text: 'saved',
						commented_upon_block_text: 'quote',
						is_resolved: false,
					},
				],
			})
		throw new Error(`Unexpected path ${url.pathname}`)
	}) as typeof fetch
	try {
		const config = {
			environment: 'local' as const,
			apiOrigin: 'http://localhost',
			syncOrigin: 'http://localhost:2',
		}
		const source = artifactSource(config, async () => 'private-token')
		const metadata = await source.list('task')
		assert.equal(metadata.length, 1)
		assert.equal(await source.content(metadata[0]), 'downloaded text')
		assert.equal(links, 2)
		assert.equal(await source.content({ ...metadata[0], fileName: 'inline.txt' }), 'inline text')
		assert.equal(await source.content(metadata[0], 'real-version'), 'archived text')
		failDownload = true
		await assert.rejects(source.content(metadata[0]), /Could not download/)
		const fresh = await source.external(metadata[0])
		assert.match(fresh, new RegExp(`signature=${links}$`))
		const app = artifactSource({ ...config, appOrigin: 'https://app.example' }, async () => 'private-token')
		assert.equal(await app.external(metadata[0]), 'https://app.example/artifacts/artifact')
		assert.throws(() => safeArtifactUrl('javascript:alert(1)'))
		assert.throws(() => safeArtifactUrl('https://user:pass@storage.example'))
		const comments = artifactCommentSource(config, async () => 'private-token')
		assert.equal((await comments.list('task'))[0].quote, 'quote')
		await assert.rejects(
			comments.create({ id: 'reply', artifactId: 'artifact', contentText: 'reply', replyToCommentId: 'comment' }),
		)
		assert.equal(calls.filter((call) => call.path.endsWith('/comments/create')).length, 1)
		assert.equal(calls.at(-1)?.body?.replyToCommentId, 'comment')
		await comments.resolve({ commentId: 'comment', isResolved: false })
		assert(calls.every((call) => !/sharing|public|\/comments\/reply/.test(call.path)))
		assert.deepEqual(calls[0].body?.where, {
			type: 'comparison',
			field: ['task_id'],
			operator: 'eq',
			value: 'task',
		})
	} finally {
		globalThis.fetch = original
	}
})
