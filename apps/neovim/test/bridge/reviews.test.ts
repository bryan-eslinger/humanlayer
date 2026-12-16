import assert from 'node:assert/strict'
import { mkdtemp, rm, readdir } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'

import type { DiffComment } from '../../../../packages/db/src/tables/diff-comments.ts'
import { snapshotStore } from '../../bridge/src/adapters/snapshots.ts'
import { createReviews, type ReviewSource, type ReviewRecipient } from '../../bridge/src/services/reviews.ts'

export function commentRow(input: Partial<DiffComment> = {}): DiffComment {
	return {
		id: 'root',
		task_id: 'task',
		organization_id: 'org',
		resource_owner_user_id: 'user',
		created_by_user_id: 'user',
		reply_to_comment_id: null,
		created_at: 1n,
		updated_at: 1n,
		content_text: 'Review <this>',
		content_json: null,
		anchor_json: {
			v: 1,
			repoId: 'repo',
			path: 'src/a.lua',
			patchHash: 'version',
			start: { side: 'old', line: 1 },
			end: { side: 'old', line: 1 },
			selectedDiff: '-base',
		},
		is_resolved: false,
		resolved_by_user_id: null,
		is_deleted: false,
		created_by_agent: false,
		...input,
	}
}
async function fixture() {
	const root = await mkdtemp(join(tmpdir(), 'review-test-'))
	const identity = {
		accountId: 'user',
		organizationId: 'org',
		environment: 'local',
		apiOrigin: 'http://localhost',
		syncOrigin: 'http://localhost:2',
	}
	let snapshots = await snapshotStore(root, identity, 'editor')
	let rows = [commentRow()]
	let recipients: ReviewRecipient[] = [
		{ id: 'older', taskId: 'task', name: 'Older session', status: 'ready_for_input', activity: 3, eligible: true },
		{ id: 'latest', taskId: 'task', name: 'Busy session', status: 'running', activity: 9, eligible: true },
		{ id: 'ineligible', taskId: 'task', name: 'Draft', status: 'draft', activity: 99, eligible: false },
	]
	const calls: { action: string; input: unknown }[] = []
	let loseSave = false,
		loseSend = false
	const source: ReviewSource = {
		list: async () => rows,
		create: async (input) => {
			calls.push({ action: 'create', input })
			rows.push(commentRow({ id: input.id, content_text: input.contentText, anchor_json: input.anchor }))
			if (loseSave) throw new Error('lost response')
		},
		reply: async (input) => {
			calls.push({ action: 'reply', input })
			rows.push(
				commentRow({
					id: input.id,
					anchor_json: null,
					reply_to_comment_id: input.rootCommentId,
					content_text: input.contentText,
				}),
			)
		},
		resolve: async (input) => {
			calls.push({ action: 'resolve', input })
			rows = rows.map((row) => (row.id === input.commentId ? { ...row, is_resolved: input.isResolved } : row))
		},
		recipients: async () => recipients,
		send: async (input) => {
			calls.push({ action: 'send', input })
			if (loseSend) throw new Error('lost response')
			return { kind: 'queued' }
		},
	}
	const events: unknown[] = []
	const service = createReviews(
		source,
		() => snapshots,
		(event) => events.push(event),
	)
	const comparison = await snapshots.capture(
		{ taskId: 'task', repoId: 'repo', path: 'src/a.lua', versionId: 'v1' },
		'base\nsecond\n',
		'current\nsecond\n',
	)
	return {
		root,
		identity,
		service,
		source,
		calls,
		events,
		comparison,
		snapshots,
		setRows: (next: DiffComment[]) => {
			rows = next
		},
		setRecipients: (next: ReviewRecipient[]) => {
			recipients = next
		},
		loseSave: () => {
			loseSave = true
		},
		loseSend: () => {
			loseSend = true
		},
		restart: async () => {
			snapshots = await snapshotStore(root, identity, 'next-editor')
			return createReviews(
				source,
				() => snapshots,
				(event) => events.push(event),
			)
		},
		cleanup: async () => {
			service.clear()
			await rm(root, { recursive: true, force: true })
		},
	}
}
test('frozen drafts survive newer baselines, missing streams, bridge/editor restart; save never sends', async () => {
	const f = await fixture()
	try {
		const draft = await f.service.freeze({ handle: f.comparison.handle, side: 'old', start: 1, end: 2 })
		await f.snapshots.capture(
			{ taskId: 'task', repoId: 'repo', path: 'src/a.lua', versionId: 'v1' },
			'moved baseline\n',
			'current\nsecond\n',
		)
		const restarted = await f.restart()
		const restored = await restarted.restore({ draft })
		assert('oldHash' in restored)
		assert.equal(await f.snapshots.body(restored.oldHash), 'base\nsecond\n')
		assert.equal((await restarted.saveComment({ draft, text: 'Exact submitted text' })).outcome, 'saved')
		assert.equal(f.calls.length, 1)
		const input = f.calls[0].input as Parameters<ReviewSource['create']>[0]
		assert.equal(input.anchor.patchHash, 'v1')
		assert.equal(input.anchor.sourceVersionId, undefined)
		assert.equal(input.anchor.selectedDiff, '-base\n+current\n second')
		assert.equal(input.anchor.start.side, 'old')
		assert(
			(
				await readdir(
					join(f.root, 'humanlayer', (await readdir(join(f.root, 'humanlayer')))[0], 'snapshots', 'pins'),
				)
			).length > 0,
		)
		restarted.clear()
	} finally {
		await f.cleanup()
	}
})
test('unknown saves retain stable IDs, block duplicates, and reconcile read-only including reordered anchors', async () => {
	const f = await fixture()
	try {
		const draft = await f.service.freeze({ handle: f.comparison.handle, side: 'new', start: 1, end: 1 })
		f.loseSave()
		const results = await Promise.all([
			f.service.saveComment({ draft, text: 'lost' }),
			f.service.saveComment({ draft, text: 'lost' }),
		])
		assert(results.some((result) => result.outcome === 'unknown'))
		assert.equal(f.calls.length, 1)
		assert.equal((await f.service.saveComment({ draft, text: 'lost' })).outcome, 'unknown')
		const restarted = await f.restart()
		assert.equal((await restarted.reconcile({ draft, text: 'lost' })).outcome, 'saved')
		assert.equal((await restarted.reconcile({ draft, text: 'different' })).outcome, 'unknown')
		assert.equal(f.calls.length, 1)
		restarted.clear()
	} finally {
		await f.cleanup()
	}
})
test('prepared delivery freezes eligible recipient, threads and text, queues once and never resolves', async () => {
	const f = await fixture()
	try {
		const preview = await f.service.prepareDelivery({ taskId: 'task' })
		assert.equal(preview.recipient.id, 'latest')
		assert.match(preview.text, /Review &lt;this&gt;/)
		assert.match(preview.text, /current placement unverified/)
		f.setRows([commentRow({ content_text: 'Changed after preview' }), commentRow({ id: 'new' })])
		f.setRecipients([
			{ id: 'older', name: 'Now more active', taskId: 'task', status: 'running', activity: 999, eligible: true },
			{ id: 'latest', taskId: 'task', name: 'Busy session', status: 'running', activity: 9, eligible: true },
		])
		await Promise.all([
			f.service.sendPrepared({ preparationId: preview.preparationId }),
			f.service.sendPrepared({ preparationId: preview.preparationId }),
		])
		assert.equal(f.calls.length, 1)
		assert.deepEqual(f.calls[0].input, {
			sessionId: 'latest',
			text: preview.text,
			intent: 'send',
			messageId: (f.calls[0].input as { messageId: string }).messageId,
			eventId: (f.calls[0].input as { eventId: string }).eventId,
		})
		assert.equal((await f.service.sendPrepared({ preparationId: preview.preparationId })).outcome, 'queued')
		const later = await f.service.prepareDelivery({ taskId: 'task' })
		assert.deepEqual(later.threadIds, ['new', 'root'])
		assert.equal((await f.service.resolve({ taskId: 'task', commentId: 'root', resolved: true })).outcome, 'saved')
		await f.service.resolve({ taskId: 'task', commentId: 'root', resolved: false })
		assert.deepEqual(
			f.calls.map((call) => call.action),
			['send', 'resolve', 'resolve'],
		)
	} finally {
		await f.cleanup()
	}
})
test('recipient loss never substitutes, restart expires previews, unknown sends never replay', async () => {
	const f = await fixture()
	try {
		const preview = await f.service.prepareDelivery({ taskId: 'task' })
		f.setRecipients([
			{ id: 'older', taskId: 'task', name: 'Other', status: 'running', activity: 100, eligible: true },
		])
		assert.equal((await f.service.sendPrepared({ preparationId: preview.preparationId })).outcome, 'expired')
		assert.equal(f.calls.length, 0)
		const next = await f.service.prepareDelivery({ taskId: 'task' })
		f.loseSend()
		assert.equal((await f.service.sendPrepared({ preparationId: next.preparationId })).outcome, 'unknown')
		assert.equal((await f.service.sendPrepared({ preparationId: next.preparationId })).outcome, 'unknown')
		f.service.clear()
		await assert.rejects(f.service.sendPrepared({ preparationId: next.preparationId }))
		assert.equal(f.calls.length, 1)
		f.setRecipients([])
		await assert.rejects(f.service.prepareDelivery({ taskId: 'task' }), /No session/)
	} finally {
		await f.cleanup()
	}
})
test('editable feedback pins recipient and supports both intents without resolving; preflight and recovery fail closed', async () => {
	const f = await fixture()
	try {
		const preview = await f.service.prepareDelivery({ taskId: 'task' })
		for (const mode of ['normal', 'interrupt']) {
			assert.equal(
				(
					await f.service.sendFeedback({
						taskId: 'task',
						sessionId: preview.recipient.id,
						text: 'Edited exact feedback',
						mode,
					})
				).outcome,
				'queued',
			)
			const input = f.calls.at(-1)!.input as Parameters<ReviewSource['send']>[0]
			assert.equal(input.text, 'Edited exact feedback')
			assert.equal(input.sessionId, 'latest')
			assert.equal(input.intent, mode === 'normal' ? 'send' : 'interrupt_and_send')
		}
		assert(f.calls.every((call) => call.action === 'send'))
		f.setRecipients([
			{ id: 'other', taskId: 'task', name: 'Other', status: 'running', activity: 100, eligible: true },
		])
		assert.equal(
			(
				await f.service.sendFeedback({
					taskId: 'task',
					sessionId: 'latest',
					text: 'Do not substitute',
					mode: 'normal',
				})
			).outcome,
			'rejected',
		)
		assert.equal(f.calls.length, 2)
		await assert.rejects(f.service.sendFeedback({ taskId: 'task', sessionId: 'other', text: ' ', mode: 'normal' }))
		let release!: () => void
		f.source.recipients = () =>
			new Promise((resolve) => {
				release = () =>
					resolve([
						{ id: 'latest', taskId: 'task', name: 'Busy', status: 'running', activity: 1, eligible: true },
					])
			})
		const pending = f.service.sendFeedback({
			taskId: 'task',
			sessionId: 'latest',
			text: 'Old account',
			mode: 'interrupt',
		})
		f.service.clear()
		release()
		assert.equal((await pending).outcome, 'rejected')
		assert.equal(f.calls.length, 2)
	} finally {
		await f.cleanup()
	}
})
test('reply persistence, ordered subscriptions and release do not send or resolve', async () => {
	const f = await fixture()
	try {
		const draft = await f.service.beginReply({ taskId: 'task', rootId: 'root' })
		await f.service.saveComment({ draft, text: 'Reply body' })
		const subscription = f.service.subscribe({ taskId: 'task' })
		await new Promise((resolve) => setTimeout(resolve, 25))
		const event = f.events[0] as {
			seq: number
			subscriptionId: string
			entities: { replies: { text: string }[] }[]
		}
		assert.equal(event.seq, 1)
		assert.equal(event.subscriptionId, subscription.subscriptionId)
		assert.equal(event.entities[0].replies[0].text, 'Reply body')
		f.service.close({ taskId: 'task' })
		assert.deepEqual(
			f.calls.map((call) => call.action),
			['reply'],
		)
	} finally {
		await f.cleanup()
	}
})
test('recovery during delivery preflight cannot dispatch, and explicit backend rejection stays rejected', async () => {
	const f = await fixture()
	try {
		const preview = await f.service.prepareDelivery({ taskId: 'task' })
		let release: (() => void) | undefined
		f.source.recipients = () =>
			new Promise((resolve) => {
				release = () =>
					resolve([
						{ id: 'latest', taskId: 'task', name: 'Busy', status: 'running', activity: 1, eligible: true },
					])
			})
		const pending = f.service.sendPrepared({ preparationId: preview.preparationId })
		f.service.clear()
		release?.()
		assert.equal((await pending).outcome, 'expired')
		assert.equal(f.calls.length, 0)
		f.source.recipients = async () => [
			{ id: 'latest', taskId: 'task', name: 'Busy', status: 'running', activity: 1, eligible: true },
		]
		f.source.send = async () => ({ kind: 'rejected' })
		const next = await f.service.prepareDelivery({ taskId: 'task' })
		assert.equal((await f.service.sendPrepared({ preparationId: next.preparationId })).outcome, 'rejected')
		assert.equal((await f.service.sendPrepared({ preparationId: next.preparationId })).outcome, 'rejected')
	} finally {
		await f.cleanup()
	}
})
