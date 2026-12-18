import { randomUUID } from 'node:crypto'

import type { BodyRow, DiffProtocol, FileRow } from '../adapters/diff-streams.ts'
import { reviewPath, type Comparison, type Snapshots } from '../adapters/snapshots.ts'
import { object, ProtocolError, text } from '../protocol.ts'

export interface DiffSource {
	follow(
		taskId: string,
		bodies: boolean,
		signal: AbortSignal,
		publish: (protocol: DiffProtocol, rows: (FileRow | BodyRow)[]) => void,
	): Promise<void>
}
type DiffPayload =
	| { kind: 'snapshot'; files: FileRow[]; availability: DiffProtocol }
	| { kind: 'comparison'; viewId: string; availability: string; comparison?: Comparison }
	| { kind: 'unavailable'; availability: 'error' }
export function createDiffs(source: DiffSource, snapshots: () => Snapshots, notify: (event: unknown) => void) {
	const tasks = new Map<
		string,
		{
			controller: AbortController
			bodyController?: AbortController
			metadataFailed: boolean
			bodyFailed: boolean
			files: FileRow[]
			bodies: BodyRow[]
			protocol: DiffProtocol
			subscriptionId: string
			generation: string
			seq: number
			views: Map<string, { repoId: string; path: string; comparison?: Comparison }>
			queue: Promise<void>
			enqueue(): void
			emit(payload: DiffPayload): void
		}
	>()
	function close(taskId: string) {
		const task = tasks.get(taskId)
		task?.controller.abort()
		task?.bodyController?.abort()
		tasks.delete(taskId)
	}
	function subscribe(input: unknown) {
		const taskId = text(object(input).taskId)
		close(taskId)
		const task = {
			controller: new AbortController(),
			metadataFailed: false,
			bodyFailed: false,
			files: [] as FileRow[],
			bodies: [] as BodyRow[],
			protocol: 'none' as DiffProtocol,
			subscriptionId: randomUUID(),
			generation: randomUUID(),
			seq: 0,
			views: new Map<string, { repoId: string; path: string; comparison?: Comparison }>(),
			queue: Promise.resolve(),
			enqueue,
			emit,
		}
		tasks.set(taskId, task)
		function emit(payload: DiffPayload) {
			if (!task.controller.signal.aborted)
				notify({
					taskId,
					subscriptionId: task.subscriptionId,
					generation: task.generation,
					seq: ++task.seq,
					...payload,
				})
		}
		async function refresh() {
			if (task.controller.signal.aborted) return
			if (task.metadataFailed || task.bodyFailed) {
				emit({ kind: 'unavailable', availability: 'error' })
				return
			}
			emit({ kind: 'snapshot', files: task.files, availability: task.protocol })
			for (const [viewId, view] of task.views) {
				const file = task.files.find(
					(file) => file.repoId === view.repoId && (file.path === view.path || file.prevPath === view.path),
				)
				let availability: string = file ? task.protocol : 'none'
				if (file?.binary) availability = 'binary'
				else if (file && task.protocol === 'versions') {
					const fileKey = `${file.repoId}:${file.prevPath ?? file.path}`
					const baseline = task.bodies.find(
						(row) => row.id === fileKey && row.fileKey === fileKey && row.repoId === file.repoId,
					)
					const version = task.bodies.find(
						(row) =>
							row.id === file.versionId &&
							row.fileKey === fileKey &&
							row.repoId === file.repoId &&
							row.path === file.path,
					)
					availability = baseline?.omittedReason || version?.omittedReason ? 'too-large' : 'waiting'
					if (baseline && version && !baseline.omittedReason && !version.omittedReason) {
						const oldBody = baseline.content,
							newBody = version.content
						if (
							(oldBody !== null || file.changeType === 'added') &&
							(newBody !== null || file.changeType === 'deleted')
						) {
							if (oldBody?.includes('\0') || newBody?.includes('\0')) availability = 'binary'
							else {
								const metadata: Omit<Comparison, 'handle' | 'oldHash' | 'newHash'> = {
									taskId,
									repoId: file.repoId,
									path: file.path,
									versionId: text(file.versionId),
								}
								if (file.prevPath) metadata.prevPath = file.prevPath
								const comparison = await snapshots().capture(metadata, oldBody ?? '', newBody ?? '')
								if (task.controller.signal.aborted || task.metadataFailed || task.bodyFailed) return
								view.comparison = comparison
								availability = 'ready'
							}
						}
					}
				}
				emit({ kind: 'comparison', viewId, availability, comparison: view.comparison })
			}
		}
		function enqueue() {
			task.queue = task.queue.then(refresh).catch(() => emit({ kind: 'unavailable', availability: 'error' }))
		}
		setImmediate(() => {
			if (!task.controller.signal.aborted)
				void source
					.follow(taskId, false, task.controller.signal, (protocol, rows) => {
						if (task.controller.signal.aborted) return
						task.protocol = protocol
						task.files = rows as FileRow[]
						enqueue()
					})
					.catch(() => {
						if (task.controller.signal.aborted) return
						task.metadataFailed = true
						emit({ kind: 'unavailable', availability: 'error' })
					})
		})
		return { subscriptionId: task.subscriptionId, generation: task.generation }
	}
	function entry(input: unknown) {
		const params = object(input),
			taskId = text(params.taskId),
			task = tasks.get(taskId)
		if (!task) throw new ProtocolError(-32004, 'Expand Changes before opening a captured file')
		return { params, taskId, task }
	}
	return {
		subscribe,
		open(input: unknown) {
			const { params, taskId, task } = entry(input),
				viewId = text(params.viewId)
			task.views.set(viewId, { repoId: text(params.repoId), path: reviewPath(text(params.path)) })
			if (!task.bodyController) {
				task.bodyFailed = false
				const controller = new AbortController()
				task.bodyController = controller
				void source
					.follow(taskId, true, controller.signal, (_protocol, rows) => {
						if (controller.signal.aborted || task.controller.signal.aborted) return
						task.bodies = rows as BodyRow[]
						task.enqueue()
					})
					.catch(() => {
						if (!controller.signal.aborted) {
							task.bodyFailed = true
							task.emit({ kind: 'unavailable', availability: 'error' })
						}
					})
			}
			task.enqueue()
			return null
		},
		async display(input: unknown) {
			const { params, task } = entry(input),
				viewId = text(params.viewId),
				view = task.views.get(viewId)
			if (!view?.comparison || view.comparison.handle !== params.handle)
				throw new ProtocolError(-32004, 'Could not load this comparison. Refresh Changes and retry.')
			return snapshots().display(view.comparison, viewId)
		},
		closeView(input: unknown) {
			const { params, task } = entry(input)
			task.views.delete(text(params.viewId))
			if (!task.views.size) {
				task.bodyController?.abort()
				task.bodyController = undefined
				task.bodyFailed = false
				task.bodies = []
			}
			return null
		},
		close(input: unknown) {
			close(text(object(input).taskId))
			return null
		},
		closeAll() {
			const pending = [...tasks.values()].map((task) => task.queue)
			for (const id of tasks.keys()) close(id)
			return Promise.all(pending).then(() => undefined)
		},
	}
}
