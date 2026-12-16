import { randomUUID } from 'node:crypto'

import { projectConversation, type ConversationRow } from '../adapters/conversation.ts'
import type { LiveSource } from '../adapters/session-stream.ts'
import { ProtocolError, object, text } from '../protocol.ts'
import { conversationChanges, conversationTransfer, type SessionEvent } from './conversation-transfer.ts'
import { followConversation, type ConversationState } from './conversation.ts'
export type { SessionEvent } from './conversation-transfer.ts'

export interface SessionSource {
	live?: LiveSource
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
	notify: (event: SessionEvent) => unknown,
	failed: (error: unknown) => void,
) {
	const active = new Map<
		string,
		{ controller: AbortController; projection?: ReturnType<typeof projectConversation> }
	>()
	const retained = new Map<string, ReturnType<typeof projectConversation>>()
	function close(sessionId: string) {
		const projection = active.get(sessionId)?.projection
		if (projection)
			retained.set(
				sessionId,
				projection.filter((e) => e.state === 'partial'),
			)
		active.get(sessionId)?.controller.abort()
		active.delete(sessionId)
	}
	return {
		overlay() {
			return [...active].flatMap(([sessionId, entry]) =>
				(entry.projection ?? []).map((event) => ({ sessionId, event })),
			)
		},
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
			let pending: ConversationState | undefined,
				publishing = false
			let previous: ConversationState | undefined
			async function drain() {
				if (publishing) return
				publishing = true
				try {
					while (pending && !entry.controller.signal.aborted) {
						const next = pending
						pending = undefined
						if (JSON.stringify(previous) === JSON.stringify(next)) continue
						const mode = previous ? 'changes' : 'snapshot'
						for (const part of conversationTransfer(
							previous ? conversationChanges(previous.events, next.events) : next.events,
							mode,
							next.coverage,
						)) {
							if (entry.controller.signal.aborted) return
							const waiting = notify({ sessionId, subscriptionId, generation, seq: ++seq, ...part })
							if (waiting instanceof Promise) await waiting
						}
						previous = next
					}
				} catch (error) {
					if (!entry.controller.signal.aborted) failed(error)
				} finally {
					publishing = false
				}
			}
			function publish(state: ConversationState) {
				if (entry.controller.signal.aborted) return
				entry.projection = state.events
				// One active transfer and one coalesced latest state, never a token-sized queue.
				pending = state
				void drain()
			}
			setImmediate(() => {
				if (entry.controller.signal.aborted) return
				const follow = source.live
					? followConversation(
							sessionId,
							(signal, callback) => source.follow(sessionId, signal, callback),
							source.live,
							publish,
							entry.controller.signal,
							retained.get(sessionId),
						)
					: source.follow(sessionId, entry.controller.signal, (rows) =>
							publish({
								events: projectConversation(rows),
								coverage: { history: 'complete', live: 'degraded', incomplete: false },
							}),
						)
				void follow.catch((error: unknown) => {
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
			} catch (error) {
				if (
					error &&
					typeof error === 'object' &&
					'status' in error &&
					[400, 401, 402, 403, 404, 409, 422].includes(Number(error.status))
				)
					return { outcome: 'rejected' }
				// A transport failure cannot prove that continuation did not commit.
				return { outcome: 'unknown' }
			}
		},
		closeAll() {
			for (const id of active.keys()) close(id)
			retained.clear()
		},
	}
}
