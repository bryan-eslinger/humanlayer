import { randomUUID } from 'node:crypto'

import type { SemanticEvent } from '../protocol.ts'

// Including JSON-RPC envelope and worst-case JSON escaping, frames stay below 256 KiB.
export const CONVERSATION_FRAME_LIMIT = 256 * 1024
const CHUNK_BYTES = 24 * 1024
export type TransferPart =
	| { kind: 'begin'; updateId: string; count: number }
	| { kind: 'chunk'; updateId: string; index: number; offset: number; data: string; complete: boolean }
	| { kind: 'commit'; updateId: string }
export type SessionEvent = { sessionId: string; subscriptionId: string; generation: string; seq: number } & TransferPart

export function* conversationTransfer(events: SemanticEvent[]): Generator<TransferPart> {
	const updateId = randomUUID()
	yield { kind: 'begin', updateId, count: events.length }
	for (const [index, event] of events.entries()) {
		const bytes = Buffer.from(JSON.stringify(event))
		for (let offset = 0; offset < bytes.length; ) {
			let end = Math.min(offset + CHUNK_BYTES, bytes.length)
			while (end < bytes.length && (bytes.readUInt8(end) & 0xc0) === 0x80) end--
			yield {
				kind: 'chunk',
				updateId,
				index: index + 1,
				offset,
				data: bytes.subarray(offset, end).toString('utf8'),
				complete: end === bytes.length,
			}
			offset = end
		}
	}
	yield { kind: 'commit', updateId }
}
