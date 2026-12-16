import { randomUUID } from 'node:crypto'
import { setTimeout } from 'node:timers/promises'

import { uuidv7 } from 'uuidv7'

import { exportArtifactThreads } from '../adapters/artifact-comments.ts'
import type { Snapshots } from '../adapters/snapshots.ts'
import { object, text, ProtocolError } from '../protocol.ts'

export interface Artifact {
	id: string
	taskId: string
	fileName: string
	contentType: string
}
export interface ArtifactSource {
	list(taskId: string, signal?: AbortSignal): Promise<Artifact[]>
	content(artifact: Artifact, versionId?: string, signal?: AbortSignal): Promise<string>
	external(artifact: Artifact): Promise<string>
	versions(artifactId: string): Promise<{ archived: { id: string; label: string }[] }>
}
export interface ArtifactThread {
	id: string
	artifactId: string
	fileName: string
	rootId: string | null
	text: string
	quote: string | null
	previous: string | null
	next: string | null
	resolved: boolean
	deleted: boolean
	author: string
}
export interface ArtifactCommentSource {
	list(taskId: string, signal?: AbortSignal): Promise<ArtifactThread[]>
	create(input: {
		id: string
		artifactId: string
		contentText: string
		commentedUponBlockText?: string
		previousBlockText?: string | null
		nextBlockText?: string | null
		replyToCommentId?: string
	}): Promise<unknown>
	resolve(input: { commentId: string; isResolved: boolean }): Promise<unknown>
}
export function visualArtifact(artifact: Artifact) {
	if (
		/\.(html?|svg|png|jpe?g|gif|webp|pdf|avif|ico|mp4|webm)$/i.test(artifact.fileName) ||
		/^(image\/|video\/|audio\/|application\/pdf|text\/html)/i.test(artifact.contentType)
	)
		return true
	const text =
		/\.(md|markdown|txt|log|json|jsonl|ya?ml|toml|xml|csv|tsv|lua|[cm]?[jt]sx?|py|rs|go|sh|css|sql|diff|patch)$/i.test(
			artifact.fileName,
		) ||
		/^text\//i.test(artifact.contentType) ||
		/^application\/(json|xml|yaml|toml)(;|$)/i.test(artifact.contentType)
	return !text
}
export const artifactText = (content: string) => content.replace(/^\uFEFF/, '').replaceAll('\r\n', '\n')
export function quotedSelection(content: string, start: number, end: number) {
	const bytes = Buffer.from(artifactText(content))
	if (
		!Number.isInteger(start) ||
		!Number.isInteger(end) ||
		start < 0 ||
		end <= start ||
		end > bytes.length ||
		(start < bytes.length && (bytes[start] & 0xc0) === 0x80) ||
		(end < bytes.length && (bytes[end] & 0xc0) === 0x80) ||
		end - start > 64 * 1024
	)
		throw new ProtocolError(-32602, 'Could not capture this selection. Choose complete text lines under 64 KiB.')
	const quote = bytes.subarray(start, end).toString('utf8')
	return {
		quote,
		previous: bytes.subarray(0, start).toString('utf8').split('\n').slice(-2).join('\n') || null,
		next: bytes.subarray(end).toString('utf8').split('\n').slice(0, 2).join('\n') || null,
	}
}
export function quotePlacement(content: string, quote: string | null) {
	if (!quote) return 'Artifact-level context; no block target'
	const first = content.indexOf(quote)
	if (first < 0) return 'Outdated context; quoted text is missing'
	if (content.indexOf(quote, first + 1) >= 0)
		return 'Ambiguous context; quoted text occurs more than once, so treat this as artifact-level feedback'
	return 'Exact quoted text match; raw text is not a web block anchor'
}
export function createArtifacts(
	source: ArtifactSource,
	comments: ArtifactCommentSource,
	snapshots: () => Snapshots,
	notify: (event: unknown) => void,
) {
	const active = new Map<string, AbortController>()
	async function descriptor(input: Record<string, unknown>) {
		const artifact = (await source.list(text(input.taskId))).find((row) => row.id === text(input.artifactId))
		if (!artifact) throw new ProtocolError(-32004, 'Could not find this artifact. Refresh its task metadata.')
		return artifact
	}
	async function rows(taskId: string, signal?: AbortSignal) {
		const metadata = await source.list(taskId, signal),
			names = new Map(metadata.map((row) => [row.id, row.fileName]))
		return (await comments.list(taskId, signal))
			.filter((row) => names.has(row.artifactId))
			.map((row) => ({ ...row, fileName: names.get(row.artifactId) ?? row.artifactId }))
	}
	async function captured(draft: Record<string, unknown>) {
		const capture = await snapshots().restoreArtifact(text(draft.artifactHandle))
		if (capture.taskId !== draft.taskId || capture.artifactId !== draft.artifactId)
			throw new ProtocolError(-32602, 'Could not match the captured artifact')
		return capture
	}
	return {
		async resolvePath(input: unknown) {
			const params = object(input),
				taskId = text(params.taskId),
				fileName = text(params.fileName)
			const matches = (await source.list(taskId)).filter(
				(row) => row.taskId === taskId && row.fileName === fileName,
			)
			if (matches.length !== 1)
				throw new ProtocolError(
					-32004,
					'Could not find a unique artifact in this task. Open the artifact picker.',
				)
			return { taskId, artifactId: matches[0].id }
		},
		async open(input: unknown) {
			const params = object(input),
				artifact = await descriptor(params)
			if (visualArtifact(artifact)) return { ...artifact, visual: true }
			const versionId = params.versionId === undefined ? undefined : text(params.versionId)
			if (versionId && !(await source.versions(artifact.id)).archived.some((row) => row.id === versionId))
				throw new ProtocolError(-32602, 'Choose an existing archived version')
			const content = await source.content(artifact, versionId)
			if (Buffer.byteLength(content) > 8 * 1024 * 1024 || content.includes('\0'))
				throw new ProtocolError(-32004, 'Could not review this artifact as text. Use the HumanLayer app.')
			const metadata: { taskId: string; artifactId: string; fileName: string; versionId?: string } = {
				taskId: artifact.taskId,
				artifactId: artifact.id,
				fileName: artifact.fileName,
			}
			if (versionId) metadata.versionId = versionId
			const capture = await snapshots().captureArtifact(metadata, content)
			return { ...artifact, ...capture, content: artifactText(content), visual: false }
		},
		async versions(input: unknown) {
			return source.versions((await descriptor(object(input))).id)
		},
		async external(input: unknown) {
			return { url: await source.external(await descriptor(object(input))) }
		},
		async freeze(input: unknown) {
			const params = object(input),
				capture = await snapshots().restoreArtifact(text(params.handle))
			const selection = quotedSelection(capture.content, Number(params.start), Number(params.end))
			const id = uuidv7()
			await snapshots().pin(capture.handle, id)
			return {
				id,
				taskId: capture.taskId,
				artifactId: capture.artifactId,
				artifactHandle: capture.handle,
				start: params.start,
				end: params.end,
				location: `${capture.fileName} (captured text)`,
				excerpt: selection.quote,
			}
		},
		async restore(draft: Record<string, unknown>) {
			const value = await captured(draft)
			return { ...value, content: artifactText(value.content) }
		},
		async matches(input: unknown) {
			const capture = await snapshots().restoreArtifact(text(object(input).handle))
			return (await rows(capture.taskId))
				.filter((row) => row.artifactId === capture.artifactId && !row.rootId && !row.deleted)
				.map((row) => ({ id: row.id, placement: quotePlacement(artifactText(capture.content), row.quote) }))
		},
		async validate(draft: Record<string, unknown>) {
			await descriptor(draft)
			if (draft.rootId) {
				if (
					!(await rows(text(draft.taskId))).some(
						(row) =>
							row.id === draft.rootId &&
							row.artifactId === draft.artifactId &&
							!row.deleted &&
							!row.rootId,
					)
				)
					throw new ProtocolError(-32004, 'Could not find this artifact thread. Refresh comments.')
				return { replyToCommentId: text(draft.rootId) }
			}
			const capture = await captured(draft),
				selection = quotedSelection(capture.content, Number(draft.start), Number(draft.end))
			await snapshots().pin(capture.handle, text(draft.id))
			return {
				commentedUponBlockText: selection.quote,
				previousBlockText: selection.previous,
				nextBlockText: selection.next,
			}
		},
		create: (input: Parameters<ArtifactCommentSource['create']>[0]) => comments.create(input),
		resolve: (input: Parameters<ArtifactCommentSource['resolve']>[0]) => comments.resolve(input),
		rows,
		async normalized(taskId: string, signal?: AbortSignal) {
			const all = await rows(taskId, signal)
			return all
				.filter((row) => !row.rootId && !row.deleted)
				.map((row) => ({
					id: row.id,
					artifactId: row.artifactId,
					text: row.text,
					resolved: row.resolved,
					location: row.fileName,
					excerpt: row.quote ?? '',
					context:
						'Captured quoted context; current placement unverified. Open the artifact to check exact matches.',
					replies: all
						.filter((reply) => reply.rootId === row.id && !reply.deleted)
						.map((reply) => ({ id: reply.id, text: reply.text })),
				}))
		},
		async export(taskId: string) {
			return exportArtifactThreads(await rows(taskId))
		},
		subscribe(input: unknown) {
			const taskId = text(object(input).taskId)
			active.get(taskId)?.abort()
			const controller = new AbortController(),
				subscriptionId = randomUUID(),
				generation = randomUUID()
			active.set(taskId, controller)
			let seq = 0
			setImmediate(() => {
				void (async () => {
					while (!controller.signal.aborted) {
						const entities = await source.list(taskId, controller.signal)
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
			const taskId = text(object(input).taskId)
			active.get(taskId)?.abort()
			active.delete(taskId)
			return null
		},
		clear() {
			for (const controller of active.values()) controller.abort()
			active.clear()
		},
	}
}
export type Artifacts = ReturnType<typeof createArtifacts>
