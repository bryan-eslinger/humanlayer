import { savedSearchOutput } from '@humanlayer/riptide-api-contract/api/sessions/events/search'

import type { ArtifactSource } from '../services/artifacts.ts'
import { visualArtifact } from '../services/artifacts.ts'
import type { DiffSource } from '../services/diffs.ts'
import type { SearchSource, SearchQuery } from '../services/search.ts'
import { apiClient } from './api.ts'
import type { Config } from './config.ts'
import type { FileRow, BodyRow, DiffProtocol } from './diff-streams.ts'
import type { Snapshots } from './snapshots.ts'

export function searchSource(
	config: Config,
	token: () => Promise<string>,
	artifacts: ArtifactSource,
	diffs: DiffSource,
	snapshots: () => Snapshots,
): SearchSource {
	const client = async () => apiClient(config.apiOrigin, await token())
	const options = (signal: AbortSignal) => ({ signal: AbortSignal.any([signal, AbortSignal.timeout(18000)]) })
	async function authorize(taskId: string, signal: AbortSignal) {
		const result = await (
			await client()
		).sync.tasks(
			{ where: { type: 'comparison', field: ['id'], operator: 'eq', value: taskId }, limit: 1 },
			options(signal),
		)
		if (!result.rows.some((row) => row.id === taskId)) throw new Error('Could not read this task')
	}
	async function taskIds(query: SearchQuery, signal: AbortSignal) {
		if (query.scope === 'task' && query.taskId) {
			await authorize(query.taskId, signal)
			return { ids: [query.taskId], partial: false }
		}
		const result = await (await client()).sync.tasks({ limit: 1000 }, options(signal))
		return { ids: result.rows.map((row) => row.id).sort(), partial: result.rows.length === 1000 }
	}
	async function readDiff(taskId: string, bodies: boolean, signal: AbortSignal) {
		signal = AbortSignal.any([signal, AbortSignal.timeout(18000)])
		const controller = new AbortController()
		return new Promise<{ protocol: DiffProtocol; rows: (FileRow | BodyRow)[] }>((resolve, reject) => {
			const abort = () => {
				controller.abort()
				reject(signal.reason)
			}
			if (signal.aborted) {
				abort()
				return
			}
			signal.addEventListener('abort', abort, { once: true })
			void diffs
				.follow(taskId, bodies, controller.signal, (protocol, rows) => {
					resolve({ protocol, rows })
					controller.abort()
				})
				.catch(reject)
				.finally(() => signal.removeEventListener('abort', abort))
		})
	}
	return {
		authorize,
		async sessionTask(sessionId, signal) {
			const result = await (
				await client()
			).sync.sessions(
				{ where: { type: 'comparison', field: ['id'], operator: 'eq', value: sessionId }, limit: 1 },
				options(signal),
			)
			const row = result.rows.find((row) => row.id === sessionId)
			return row ? { taskId: row.task_id } : undefined
		},
		async saved(input, signal) {
			return savedSearchOutput.parse(await (await client()).sessions.events.search(input, options(signal)))
		},
		async *captures(query, signal) {
			const tasks = await taskIds(query, signal)
			if (tasks.partial) yield { unavailable: 'Task limit reached; narrow the search to one task.' }
			for (const taskId of tasks.ids) {
				signal.throwIfAborted()
				try {
					// Explicit task ACL check precedes every broader metadata/body stream read.
					await authorize(taskId, signal)
					if (query.source === 'artifacts') {
						for (const artifact of (await artifacts.list(taskId, signal)).sort((a, b) =>
							a.id.localeCompare(b.id),
						)) {
							signal.throwIfAborted()
							if (visualArtifact(artifact)) {
								yield { unavailable: `${artifact.fileName}: non-text content was not searched` }
								continue
							}
							try {
								const content = await artifacts.content(artifact, undefined, signal)
								if (content.includes('\0') || Buffer.byteLength(content) > 8 * 1024 * 1024) {
									yield { unavailable: `${artifact.fileName}: text unavailable` }
									continue
								}
								const capture = await snapshots().captureArtifact(
									{ taskId, artifactId: artifact.id, fileName: artifact.fileName },
									content,
								)
								yield {
									kind: 'artifact',
									taskId,
									captureId: capture.handle,
									label: artifact.fileName,
									content,
								}
							} catch {
								signal.throwIfAborted()
								yield { unavailable: `${artifact.fileName}: could not read captured text` }
							}
						}
					} else {
						const metadata = await readDiff(taskId, false, signal)
						if (metadata.protocol !== 'versions') {
							yield { unavailable: 'Captured changes expired, are missing, or require a daemon update' }
							continue
						}
						const bodies = await readDiff(taskId, true, signal)
						for (const file of metadata.rows
							.filter((row): row is FileRow => 'changeType' in row)
							.sort((a, b) => `${a.repoId}:${a.path}`.localeCompare(`${b.repoId}:${b.path}`))) {
							const key = `${file.repoId}:${file.prevPath ?? file.path}`
							const base = bodies.rows.find(
								(row): row is BodyRow =>
									!('changeType' in row) &&
									row.id === key &&
									row.fileKey === key &&
									row.repoId === file.repoId,
							)
							const version = bodies.rows.find(
								(row): row is BodyRow =>
									!('changeType' in row) &&
									row.id === file.versionId &&
									row.fileKey === key &&
									row.repoId === file.repoId &&
									row.path === file.path,
							)
							if (
								file.binary ||
								!base ||
								!version ||
								base.omittedReason ||
								version.omittedReason ||
								(base.content === null && file.changeType !== 'added') ||
								(version.content === null && file.changeType !== 'deleted') ||
								base.content?.includes('\0') ||
								version.content?.includes('\0') ||
								Buffer.byteLength(base.content ?? '') > 8 * 1024 * 1024 ||
								Buffer.byteLength(version.content ?? '') > 8 * 1024 * 1024
							) {
								yield { unavailable: `${file.path}: binary, omitted, or incomplete capture` }
								continue
							}
							const oldBody = base.content ?? '',
								newBody = version.content ?? ''
							const capture = await snapshots().capture(
								{
									taskId,
									repoId: file.repoId,
									path: file.path,
									prevPath: file.prevPath,
									versionId: file.versionId ?? '',
								},
								oldBody,
								newBody,
							)
							for (const side of ['old', 'new'] as const)
								yield {
									kind: 'diff',
									taskId,
									captureId: capture.handle,
									label: `${file.repoId}:${file.path} (${side})`,
									content: side === 'old' ? oldBody : newBody,
									side,
								}
						}
					}
				} catch {
					signal.throwIfAborted()
					yield { unavailable: 'Could not read task captures; access or content may be unavailable' }
				}
			}
		},
	}
}
