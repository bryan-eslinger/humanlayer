import { randomUUID } from 'node:crypto'

import { projectConversation, type ConversationRow } from '../adapters/conversation.ts'
import { ProtocolError, object, text } from '../protocol.ts'
import { conversationTransfer, type SessionEvent } from './conversation-transfer.ts'
export type { SessionEvent } from './conversation-transfer.ts'

export interface SessionSource {
	follow(sessionId: string, signal: AbortSignal, publish: (rows: ConversationRow[]) => void): Promise<void>
	send(input: {
		sessionId: string
		text: string
		intent: 'send' | 'interrupt_and_send'
		messageId: string
		eventId: string
	}): Promise<{ kind: 'queued' | 'continued' | 'rejected' }>
}

export function createSessions(
	source: SessionSource,
	notify: (event: SessionEvent) => void,
	failed: (error: unknown) => void,
) {
	const active = new Map<
		string,
		{ controller: AbortController; projection?: ReturnType<typeof projectConversation> }
	>()
	function close(sessionId: string) {
		active.get(sessionId)?.controller.abort()
		active.delete(sessionId)
	}
	return {
		open(input: unknown) {
			const sessionId = text(object(input).sessionId)
			if (Buffer.byteLength(sessionId) > 1024)
				throw new ProtocolError(-32602, 'Could not open the session. Choose a session from the task list.')
			close(sessionId)
			const entry = {
				controller: new AbortController(),
				projection: undefined as ReturnType<typeof projectConversation> | undefined,
			}
			active.set(sessionId, entry)
			const subscriptionId = randomUUID(),
				generation = randomUUID()
			let seq = 0
			setImmediate(() => {
				if (entry.controller.signal.aborted) return
				void source
					.follow(sessionId, entry.controller.signal, (rows) => {
						if (entry.controller.signal.aborted) return
						const next = projectConversation(rows)
						const previous = entry.projection
						entry.projection = next
						if (JSON.stringify(previous) === JSON.stringify(next)) return
						for (const part of conversationTransfer(next)) {
							if (entry.controller.signal.aborted) return
							notify({ sessionId, subscriptionId, generation, seq: ++seq, ...part })
						}
					})
					.catch((error: unknown) => {
						if (!entry.controller.signal.aborted) failed(error)
					})
			})
			return { subscriptionId, generation }
		},
		close(input: unknown) {
			close(text(object(input).sessionId))
			return null
		},
		async sendPrompt(input: unknown) {
			const params = object(input)
			const sessionId = text(params.sessionId),
				prompt = text(params.text)
			if (!prompt.trim() || !['normal', 'interrupt'].includes(String(params.mode)))
				throw new ProtocolError(-32602, 'Could not send the prompt. Enter text and choose a send action.')
			try {
				const result = await source.send({
					sessionId,
					text: prompt,
					intent: params.mode === 'normal' ? 'send' : 'interrupt_and_send',
					messageId: randomUUID(),
					eventId: randomUUID(),
				})
				if (result.kind === 'rejected') return { outcome: 'rejected' }
				return { outcome: result.kind }
			} catch {
				// A transport failure cannot prove that continuation did not commit.
				return { outcome: 'unknown' }
			}
		},
		closeAll() {
			for (const id of active.keys()) close(id)
		},
	}
}
