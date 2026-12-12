import { setTimeout } from 'node:timers/promises'

import { DurableStream, stream } from '@durable-streams/client'
import {
	parseTaskDiffFileBaselineRow,
	parseTaskDiffFileRow,
	parseTaskDiffFileVersionRow,
	type TaskDiffFileRowType,
	type TaskDiffFileBaselineRowType,
	type TaskDiffFileVersionRowType,
} from '@humanlayer/streams/diff'

import { object, text } from '../protocol.ts'
import type { DiffSource } from '../services/diffs.ts'
import type { Config } from './config.ts'
import { reviewPath } from './snapshots.ts'

export type FileRow = TaskDiffFileRowType
export type BodyRow = TaskDiffFileBaselineRowType | TaskDiffFileVersionRowType
export type DiffProtocol = 'versions' | 'update-required' | 'none'

export function materializeDiff(
	items: unknown[],
	rows: Map<string, FileRow | BodyRow>,
	taskId: string,
	bodies: boolean,
) {
	for (const input of items) {
		const message = object(input),
			headers = object(message.headers)
		if (headers.control === 'reset' || headers.control === 'snapshot-start') {
			rows.clear()
			continue
		}
		if (headers.control === 'snapshot-end') continue
		const key = text(message.key),
			type = text(message.type)
		if (!(bodies ? ['task-diff-file-baseline', 'task-diff-file-version'] : ['task-diff-file']).includes(type))
			throw new Error('Could not read captured changes')
		if (headers.operation === 'delete') {
			rows.delete(`${type}:${key}`)
			continue
		}
		if (headers.operation !== 'insert' && headers.operation !== 'update')
			throw new Error('Could not read captured changes')
		const row =
			type === 'task-diff-file'
				? parseTaskDiffFileRow(message.value)
				: type === 'task-diff-file-baseline'
					? parseTaskDiffFileBaselineRow(message.value)
					: parseTaskDiffFileVersionRow(message.value)
		if (row.taskId !== taskId || row.id !== key) throw new Error('Could not verify captured file identity')
		reviewPath(row.path)
		if ('prevPath' in row && row.prevPath) reviewPath(row.prevPath)
		rows.set(`${type}:${key}`, row)
	}
}

export function diffSource(
	config: Config,
	token: () => Promise<string>,
	organizationId: string,
	fetcher: typeof fetch = fetch,
): DiffSource {
	function options(taskId: string, name: string) {
		return {
			url: `${config.syncOrigin}/v2/streams/organizations/${encodeURIComponent(organizationId)}/tasks/${encodeURIComponent(taskId)}/${name}`,
			headers: { Authorization: async () => `Bearer ${await token()}` },
			fetch: fetcher,
			backoffOptions: { initialDelay: 250, maxDelay: 20000, multiplier: 2, maxRetries: 0 },
		}
	}
	async function probe(taskId: string, signal: AbortSignal): Promise<DiffProtocol> {
		const [versions, patches] = await Promise.all(
			['diff-file-versions', 'diff-patches'].map((name) =>
				new DurableStream(options(taskId, name)).head({ signal }),
			),
		)
		return versions?.exists ? 'versions' : patches?.exists ? 'update-required' : 'none'
	}
	return {
		async follow(taskId, bodies, signal, publish) {
			let rows = new Map<string, FileRow | BodyRow>(),
				offset: string | undefined
			let previousProtocol: DiffProtocol | undefined
			while (!signal.aborted) {
				const protocol = await probe(taskId, signal)
				if (protocol !== previousProtocol) {
					rows = new Map()
					offset = undefined
					previousProtocol = protocol
				}
				if (protocol === 'none' || (bodies && protocol !== 'versions')) publish(protocol, [])
				else {
					try {
						const response = await stream<unknown>({
							...options(taskId, bodies ? 'diff-file-versions' : 'diff-files'),
							offset,
							live: false,
							signal,
						})
						const items = await response.json()
						materializeDiff(items, rows, taskId, bodies)
						offset = response.offset
						publish(protocol, [...rows.values()])
					} catch (error) {
						const status = (error as { status?: number }).status
						if (![404, 409, 410, 416].includes(status ?? 0)) throw error
						rows.clear()
						offset = undefined
						publish('none', [])
					}
				}
				await setTimeout(1000, undefined, { signal })
			}
		},
	}
}
