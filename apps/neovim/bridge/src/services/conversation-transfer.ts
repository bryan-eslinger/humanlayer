import { randomUUID } from 'node:crypto'

import type { SemanticEvent, ConversationCoverage } from '../protocol.ts'

// Including JSON-RPC envelope and worst-case JSON escaping, frames stay below 256 KiB.
export const CONVERSATION_FRAME_LIMIT = 256 * 1024
const CHUNK_BYTES = 24 * 1024
export type TransferPart =
	| { kind: 'begin'; updateId: string; count: number; mode?: 'snapshot' | 'changes'; coverage?: ConversationCoverage }
	| { kind: 'chunk'; updateId: string; index: number; offset: number; data: string; complete: boolean }
	| { kind: 'commit'; updateId: string }
export type SessionEvent = { sessionId: string; subscriptionId: string; generation: string; seq: number } & TransferPart

export type ConversationPatch = SemanticEvent | { kind: 'append'; id: string; expectedBytes: number; text: string }

export function conversationChanges(previous: SemanticEvent[], next: SemanticEvent[]): ConversationPatch[] {
	const old = new Map(previous.map((event) => [event.id, event]))
	return next.flatMap((event): ConversationPatch[] => {
		const before = old.get(event.id)
		if (JSON.stringify(before) === JSON.stringify(event)) return []
		if (
			before &&
			before.state === 'partial' &&
			event.state === 'partial' &&
			'text' in before &&
			'text' in event &&
			event.text.startsWith(before.text) &&
			JSON.stringify({ ...before, text: '' }) === JSON.stringify({ ...event, text: '' })
		) {
			return [
				{
					kind: 'append',
					id: event.id,
					expectedBytes: Buffer.byteLength(before.text),
					text: event.text.slice(before.text.length),
				},
			]
		}
		return [event]
	})
}

export function* conversationTransfer(
	events: ConversationPatch[],
	mode: 'snapshot' | 'changes' = 'snapshot',
	coverage?: ConversationCoverage,
): Generator<TransferPart> {
	const updateId = randomUUID()
	yield { kind: 'begin', updateId, count: events.length, mode, coverage }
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
