import { randomUUID } from 'node:crypto'
import { setTimeout } from 'node:timers/promises'

import {
	QueueSnapshotSchema,
	QueueWriteInputSchema,
	QueueWriteResultSchema,
	QueueOperationResultSchema,
} from '@humanlayer/riptide-api-contract/api/sessions/queued-messages'
import type { RiptideApiInputs, RiptideApiOutputs } from '@humanlayer/riptide-api-contract/contract-router'

import { object, text, ProtocolError } from '../protocol.ts'

export type QueueSnapshot = RiptideApiOutputs['sessions']['queuedMessages']['read']
export type QueueWrite = RiptideApiInputs['sessions']['queuedMessages']['write']
export interface QueueSource {
	read(sessionId: string, signal?: AbortSignal): Promise<QueueSnapshot>
	write(input: QueueWrite): Promise<RiptideApiOutputs['sessions']['queuedMessages']['write']>
	operation(input: {
		sessionId: string
		operationId: string
	}): Promise<RiptideApiOutputs['sessions']['queuedMessages']['operation']>
}
export function createQueue(source: QueueSource, notify: (event: unknown) => unknown) {
	const active = new Map<string, AbortController>()
	function close(sessionId: string) {
		active.get(sessionId)?.abort()
		active.delete(sessionId)
	}
	return {
		open(input: unknown) {
			const sessionId = text(object(input).sessionId)
			close(sessionId)
			const controller = new AbortController()
			active.set(sessionId, controller)
			const subscriptionId = randomUUID(),
				generation = randomUUID()
			let seq = 0
			setImmediate(() => {
				void (async () => {
					while (!controller.signal.aborted) {
						try {
							const snapshot = QueueSnapshotSchema.parse(await source.read(sessionId, controller.signal))
							if (!controller.signal.aborted)
								await notify({ sessionId, subscriptionId, generation, seq: ++seq, ...snapshot })
						} catch {
							if (!controller.signal.aborted)
								await notify({ sessionId, subscriptionId, generation, seq: ++seq, stale: true })
						}
						await setTimeout(1000, undefined, { signal: controller.signal }).catch(() => undefined)
					}
				})()
			})
			return { subscriptionId, generation }
		},
		close(input: unknown) {
			close(text(object(input).sessionId))
			return null
		},
		closeAll() {
			for (const sessionId of active.keys()) close(sessionId)
		},
		async read(input: unknown) {
			return QueueSnapshotSchema.parse(await source.read(text(object(input).sessionId)))
		},
		async write(input: unknown) {
			const parsed = QueueWriteInputSchema.safeParse(input)
			if (!parsed.success)
				throw new ProtocolError(
					-32602,
					'Could not save the queue. Check the message identities and selected message before writing.',
				)
			try {
				return QueueWriteResultSchema.parse(await source.write(parsed.data))
			} catch {
				return { kind: 'unknown' as const }
			}
		},
		async operation(input: unknown) {
			const params = object(input)
			const result = await source.operation({
				sessionId: text(params.sessionId),
				operationId: text(params.operationId),
			})
			return { result: result.result === null ? null : QueueOperationResultSchema.parse(result.result) }
		},
	}
}
