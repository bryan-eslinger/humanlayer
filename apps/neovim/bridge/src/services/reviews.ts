import { randomUUID } from 'node:crypto'
import { setTimeout } from 'node:timers/promises'

import { uuidv7 } from 'uuidv7'

import type { DiffCommentAnchor } from '../../../../../packages/db/src/zodschemas/diff-comment-anchor.ts'
import { getComparisonDiff } from '../../../../../packages/ui/src/lib/diff-review/build-code-view-items.ts'
import { buildDiffCommentSelectedDiff } from '../../../../../packages/ui/src/lib/diff-review/diff-comment-excerpt.ts'
import { exportDiffComments } from '../../../../../packages/ui/src/lib/diff-review/export-diff-comments.ts'
import type {
	ProjectableDiffComment,
	ProjectedDiffThread,
} from '../../../../../packages/ui/src/lib/diff-review/project-diff-comments.ts'
import type { Snapshots } from '../adapters/snapshots.ts'
import { object, ProtocolError, text } from '../protocol.ts'
import { quotedSelection, type Artifacts } from './artifacts.ts'
import type { SessionSource } from './sessions.ts'

export interface ReviewRecipient {
	id: string
	taskId: string
	name: string
	status: string
	activity: number
	eligible: boolean
}
export interface ReviewSource {
	list(taskId: string, signal?: AbortSignal): Promise<ProjectableDiffComment[]>
	create(input: { id: string; taskId: string; contentText: string; anchor: DiffCommentAnchor }): Promise<unknown>
	reply(input: { id: string; taskId: string; rootCommentId: string; contentText: string }): Promise<unknown>
	resolve(input: { commentId: string; isResolved: boolean }): Promise<unknown>
	recipients(taskId: string): Promise<ReviewRecipient[]>
	send: SessionSource['send']
}
export interface ReviewDraft {
	id: string
	taskId: string
	handle?: string
	side?: 'old' | 'new'
	start?: number
	end?: number
	rootId?: string
	artifactId?: string
	location: string
	excerpt?: string
}
export function frozenAnchor(
	comparison: Awaited<ReturnType<Snapshots['restore']>>,
	body: string,
	input: Record<string, unknown>,
	otherBody: string,
): DiffCommentAnchor {
	const side = input.side
	const start = Number(input.start),
		end = Number(input.end)
	const lines = body
		.replace(/^\uFEFF/, '')
		.replaceAll('\r\n', '\n')
		.split('\n')
	if (lines.at(-1) === '') lines.pop()
	if (
		(side !== 'old' && side !== 'new') ||
		!Number.isInteger(start) ||
		!Number.isInteger(end) ||
		start < 1 ||
		end < start ||
		end > lines.length
	)
		throw new ProtocolError(-32602, 'Could not anchor this selection. Choose captured text lines.')
	const normalize = (value: string) => value.replace(/^\uFEFF/, '').replaceAll('\r\n', '\n')
	const parsed = getComparisonDiff({
		fileId: comparison.handle,
		oldFile: {
			name: comparison.prevPath ?? comparison.path,
			contents: normalize(side === 'old' ? body : otherBody),
		},
		newFile: { name: comparison.path, contents: normalize(side === 'new' ? body : otherBody) },
	})
	const range: Pick<DiffCommentAnchor, 'start' | 'end'> = { start: { side, line: start }, end: { side, line: end } }
	const excerpt = parsed && buildDiffCommentSelectedDiff(parsed, range)
	if (!excerpt) throw new ProtocolError(-32602, 'Could not capture the selected rows. Choose captured text lines.')
	return {
		v: 1,
		repoId: comparison.repoId,
		path: comparison.path,
		patchHash: comparison.versionId,
		// Task-start baselines have no immutable backend sourceVersionId. Never invent one.
		start: { side, line: start },
		end: { side, line: end },
		selectedDiff: excerpt,
	}
}
function threads(rows: ProjectableDiffComment[]): ProjectedDiffThread[] {
	return rows
		.filter((row) => row.anchor_json && !row.reply_to_comment_id && !row.is_deleted)
		.sort((a, b) => Number(a.created_at) - Number(b.created_at) || a.id.localeCompare(b.id))
		.map((root) => ({
			root,
			replies: rows.filter((row) => row.reply_to_comment_id === root.id),
			// Without a loaded, verified baseline, even an identical right version cannot prove old-side currency.
			placement: {
				status: 'file-missing',
				repoId: root.anchor_json?.repoId ?? '',
				path: root.anchor_json?.path ?? '',
			},
		}))
}
export function createReviews(
	source: ReviewSource,
	snapshots: () => Snapshots,
	notify: (event: unknown) => void,
	artifacts?: Artifacts,
) {
	const active = new Map<string, AbortController>()
	const mutations = new Map<string, string>()
	const prepared = new Map<
		string,
		{
			preview: {
				preparationId: string
				taskId: string
				recipient: { id: string; name: string }
				text: string
				threadIds: readonly string[]
			}
			state: string
		}
	>()
	let epoch = 0
	function close(taskId: string) {
		active.get(taskId)?.abort()
		active.delete(taskId)
	}
	async function anchor(draft: Record<string, unknown>) {
		const comparison = await snapshots().restore(text(draft.handle))
		if (comparison.taskId !== draft.taskId) throw new ProtocolError(-32602, 'Could not match the captured task')
		return frozenAnchor(
			comparison,
			await snapshots().body(draft.side === 'old' ? comparison.oldHash : comparison.newHash),
			draft,
			await snapshots().body(draft.side === 'old' ? comparison.newHash : comparison.oldHash),
		)
	}
	async function normalized(taskId: string, signal?: AbortSignal) {
		const diffThreads = threads(await source.list(taskId, signal)).map((thread) => ({
			id: thread.root.id,
			text: thread.root.content_text,
			resolved: thread.root.is_resolved,
			location: `${thread.root.anchor_json?.repoId}: ${thread.root.anchor_json?.path} (${thread.root.anchor_json?.start.side} ${thread.root.anchor_json?.start.line}-${thread.root.anchor_json?.end.line})`,
			excerpt: thread.root.anchor_json?.selectedDiff ?? '',
			context: 'Captured context; compare current code before acting',
			replies: thread.replies.map((reply) => ({
				id: reply.id,
				text: reply.is_deleted ? 'Comment deleted' : reply.content_text,
			})),
		}))
		const artifactThreads = artifacts ? await artifacts.normalized(taskId, signal) : []
		return [...diffThreads, ...artifactThreads]
	}
	return {
		async sendFeedback(input: unknown) {
			const params = object(input),
				generation = epoch
			const taskId = text(params.taskId),
				sessionId = text(params.sessionId),
				body = text(params.text)
			if (!body.trim() || (params.mode !== 'normal' && params.mode !== 'interrupt'))
				throw new ProtocolError(-32602, 'Enter feedback and choose normal or interrupt delivery')
			const recipient = (await source.recipients(taskId)).find(
				(row) => row.id === sessionId && row.taskId === taskId && row.eligible,
			)
			if (!recipient || generation !== epoch) return { outcome: 'rejected' }
			try {
				const result = await source.send({
					sessionId,
					text: body,
					intent: params.mode === 'interrupt' ? 'interrupt_and_send' : 'send',
					messageId: randomUUID(),
					eventId: randomUUID(),
				})
				return { outcome: result.kind }
			} catch {
				return { outcome: 'unknown' }
			}
		},
		async freeze(input: unknown): Promise<ReviewDraft> {
			const params = object(input),
				handle = text(params.handle)
			const comparison = await snapshots().restore(handle)
			const draft = { ...params, taskId: comparison.taskId }
			const captured = await anchor(draft),
				id = randomUUID()
			await snapshots().pin(handle, id)
			return {
				id,
				taskId: comparison.taskId,
				handle,
				side: captured.start.side,
				start: captured.start.line,
				end: captured.end.line,
				location: `${comparison.repoId}: ${comparison.path} (${captured.start.side} ${captured.start.line}-${captured.end.line})`,
				excerpt: captured.selectedDiff,
			}
		},
		async beginReply(input: unknown): Promise<ReviewDraft> {
			const params = object(input),
				taskId = text(params.taskId),
				rootId = text(params.rootId)
			const artifact =
				artifacts &&
				(await artifacts.rows(taskId)).find((row) => row.id === rootId && !row.rootId && !row.deleted)
			if (artifact)
				return {
					id: uuidv7(),
					taskId,
					rootId,
					artifactId: artifact.artifactId,
					location: `Reply on ${artifact.fileName}`,
				}
			if (!(await source.list(taskId)).some((row) => row.id === rootId && row.anchor_json && !row.is_deleted))
				throw new ProtocolError(-32004, 'Could not find this thread. Refresh comments.')
			return { id: randomUUID(), taskId, rootId, location: `Reply to ${rootId}` }
		},
		async restore(input: unknown) {
			const draft = object(object(input).draft)
			if (draft.artifactId && artifacts) return artifacts.restore(draft)
			await anchor(draft)
			await snapshots().pin(text(draft.handle), text(draft.id))
			return snapshots().display(await snapshots().restore(text(draft.handle)), text(draft.id))
		},
		async saveComment(input: unknown) {
			const generation = epoch
			const params = object(input),
				draft = object(params.draft),
				id = text(draft.id),
				taskId = text(draft.taskId),
				contentText = text(params.text)
			if (!contentText.trim()) throw new ProtocolError(-32602, 'Enter a comment before saving')
			if (mutations.has(id)) return { outcome: mutations.get(id), commentId: id }
			const artifactAnchor = draft.artifactId && artifacts ? await artifacts.validate(draft) : undefined
			const captured = artifactAnchor || draft.rootId ? undefined : await anchor(draft)
			if (captured) await snapshots().pin(text(draft.handle), id)
			if (generation !== epoch) throw new ProtocolError(-32004, 'Reconnect before publishing this draft')
			if (mutations.has(id)) return { outcome: mutations.get(id), commentId: id }
			mutations.set(id, 'pending')
			try {
				if (artifactAnchor && artifacts)
					await artifacts.create({ id, artifactId: text(draft.artifactId), contentText, ...artifactAnchor })
				else if (draft.rootId)
					await source.reply({ id, taskId, rootCommentId: text(draft.rootId), contentText })
				else if (captured) await source.create({ id, taskId, contentText, anchor: captured })
				mutations.set(id, 'saved')
				return { outcome: 'saved', commentId: id }
			} catch {
				mutations.set(id, 'unknown')
				return { outcome: 'unknown', commentId: id }
			}
		},
		async reconcile(input: unknown) {
			const params = object(input),
				draft = object(params.draft)
			if (draft.artifactId && artifacts) {
				const row = (await artifacts.rows(text(draft.taskId))).find(
					(row) => row.id === draft.id && row.artifactId === draft.artifactId,
				)
				const expected = draft.rootId ? undefined : await artifacts.restore(draft)
				const selection = expected && quotedSelection(expected.content, Number(draft.start), Number(draft.end))
				const matches =
					row &&
					row.text === params.text &&
					(draft.rootId
						? row.rootId === draft.rootId
						: !row.rootId &&
							row.quote === selection?.quote &&
							row.previous === selection?.previous &&
							row.next === selection?.next)
				if (matches) mutations.set(text(draft.id), 'saved')
				return { outcome: matches ? 'saved' : 'unknown', commentId: draft.id }
			}
			const row = (await source.list(text(draft.taskId))).find((row) => row.id === draft.id)
			const expected = draft.rootId ? undefined : await anchor(draft)
			const matches =
				row &&
				row.content_text === params.text &&
				(draft.rootId
					? row.reply_to_comment_id === draft.rootId
					: row.anchor_json?.repoId === expected?.repoId &&
						row.anchor_json?.path === expected?.path &&
						row.anchor_json?.patchHash === expected?.patchHash &&
						row.anchor_json?.start.side === expected?.start.side &&
						row.anchor_json?.start.line === expected?.start.line &&
						row.anchor_json?.end.side === expected?.end.side &&
						row.anchor_json?.end.line === expected?.end.line &&
						row.anchor_json?.selectedDiff === expected?.selectedDiff &&
						row.anchor_json?.sourceVersionId === expected?.sourceVersionId)
			if (matches) mutations.set(text(draft.id), 'saved')
			return { outcome: matches ? 'saved' : 'unknown', commentId: draft.id }
		},
		subscribe(input: unknown) {
			const taskId = text(object(input).taskId)
			close(taskId)
			const controller = new AbortController(),
				subscriptionId = randomUUID(),
				generation = randomUUID()
			active.set(taskId, controller)
			let seq = 0
			setImmediate(() => {
				void (async () => {
					while (!controller.signal.aborted) {
						const entities = await normalized(taskId, controller.signal)
						if (!controller.signal.aborted)
							notify({ taskId, subscriptionId, generation, seq: ++seq, kind: 'snapshot', entities })
						await setTimeout(1000, undefined, { signal: controller.signal })
					}
				})().catch(() => {
					if (!controller.signal.aborted)
						notify({ taskId, subscriptionId, generation, seq: ++seq, kind: 'unavailable' })
				})
			})
			return { subscriptionId, generation }
		},
		close(input: unknown) {
			close(text(object(input).taskId))
			return null
		},
		async resolve(input: unknown) {
			const generation = epoch
			const params = object(input),
				taskId = text(params.taskId),
				commentId = text(params.commentId)
			if (typeof params.resolved !== 'boolean') throw new ProtocolError(-32602, 'Choose resolve or reopen')
			const key = `resolve:${commentId}`
			if (mutations.has(key)) return { outcome: mutations.get(key) }
			const artifact =
				artifacts &&
				(await artifacts.rows(taskId)).find((row) => row.id === commentId && !row.rootId && !row.deleted)
			if (
				!artifact &&
				!(await source.list(taskId)).some((row) => row.id === commentId && row.anchor_json && !row.is_deleted)
			)
				throw new ProtocolError(-32004, 'Could not find this thread. Refresh comments.')
			if (generation !== epoch)
				throw new ProtocolError(-32004, 'Reconnect and inspect this thread before resolving')
			if (mutations.has(key)) return { outcome: mutations.get(key) }
			mutations.set(key, 'pending')
			try {
				if (artifact && artifacts) await artifacts.resolve({ commentId, isResolved: params.resolved })
				else await source.resolve({ commentId, isResolved: params.resolved })
				mutations.delete(key)
				return { outcome: 'saved' }
			} catch {
				mutations.set(key, 'unknown')
				return { outcome: 'unknown' }
			}
		},
		async prepareDelivery(input: unknown) {
			const taskId = text(object(input).taskId),
				generation = epoch
			const recipients = (await source.recipients(taskId))
				.filter((row) => row.taskId === taskId && row.eligible)
				.sort((a, b) => b.activity - a.activity || a.id.localeCompare(b.id))
			const recipient = recipients[0]
			if (!recipient)
				throw new ProtocolError(-32004, 'No session can receive feedback. Your comments remain saved.')
			const exported = exportDiffComments(threads(await source.list(taskId)))
			const artifactExport = artifacts ? await artifacts.export(taskId) : { text: '', threadIds: [] }
			if (!exported.rootCommentIds.length && !artifactExport.threadIds.length)
				throw new ProtocolError(-32004, 'Save an open comment before sending feedback')
			if (generation !== epoch) throw new ProtocolError(-32004, 'Prepare a new preview after reconnecting')
			const preparationId = randomUUID()
			// The exporter has no unverified placement state. Do not claim a baseline changed without proof.
			const feedback = exported.xml.replaceAll(
				'state="outdated; file has changed since comment was left"',
				'state="captured context; current placement unverified"',
			)
			const preview = Object.freeze({
				preparationId,
				taskId,
				recipient: Object.freeze({ id: recipient.id, name: recipient.name }),
				text: [feedback, artifactExport.text].filter(Boolean).join('\n\n'),
				threadIds: Object.freeze([...exported.rootCommentIds, ...artifactExport.threadIds]),
			})
			prepared.set(preparationId, { preview, state: 'prepared' })
			return preview
		},
		async sendPrepared(input: unknown) {
			const entry = prepared.get(text(object(input).preparationId)),
				generation = epoch
			if (!entry) throw new ProtocolError(-32004, 'This preview expired. Prepare and confirm a new batch.')
			if (entry.state !== 'prepared') return { outcome: entry.state }
			entry.state = 'pending'
			try {
				const current = (await source.recipients(entry.preview.taskId)).find(
					(row) =>
						row.id === entry.preview.recipient.id && row.taskId === entry.preview.taskId && row.eligible,
				)
				if (!current || epoch !== generation) {
					entry.state = 'expired'
					return { outcome: 'expired' }
				}
			} catch {
				entry.state = 'expired'
				return { outcome: 'expired' }
			}
			try {
				const result = await source.send({
					sessionId: entry.preview.recipient.id,
					text: entry.preview.text,
					intent: 'send',
					messageId: randomUUID(),
					eventId: randomUUID(),
				})
				entry.state = result.kind
				return { outcome: result.kind }
			} catch {
				entry.state = 'unknown'
				return { outcome: 'unknown' }
			}
		},
		clear() {
			epoch++
			prepared.clear()
			mutations.clear()
			for (const id of active.keys()) close(id)
		},
	}
}
