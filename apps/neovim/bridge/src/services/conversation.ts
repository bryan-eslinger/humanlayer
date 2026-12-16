import { setTimeout as delay } from 'node:timers/promises'

import type { StreamEvent } from '@humanlayer/streams/events'

import { projectConversation, type ConversationRow } from '../adapters/conversation.ts'
import type { LiveSource } from '../adapters/session-stream.ts'
import type { ConversationCoverage, SemanticEvent } from '../protocol.ts'

export type ConversationState = { events: SemanticEvent[]; coverage: ConversationCoverage }
type Block = {
	event: SemanticEvent & { text: string }
	next: number
	pending: Map<number, string>
	started: boolean
	lost: boolean
}

export function conversationModel(initial: SemanticEvent[] = []) {
	const saved = new Map(initial.filter((e) => e.state === 'persisted').map((e) => [e.id, e]))
	const blocks = new Map<string, Block>()
	const retained = new Map(initial.filter((e) => e.state === 'partial' && 'text' in e).map((e) => [e.id, e]))
	for (const event of initial)
		if (event.state === 'partial' && 'text' in event)
			blocks.set(event.id, { event, next: 0, pending: new Map(), started: false, lost: true })
	const coverage: ConversationCoverage = { history: 'loading', live: 'connecting', incomplete: blocks.size > 0 }
	return {
		coverage,
		history(rows: ConversationRow[]) {
			for (const event of projectConversation(rows)) {
				saved.set(event.id, event)
				blocks.delete(event.id)
				retained.delete(event.id)
			}
			coverage.history = 'complete'
		},
		receive(record: StreamEvent) {
			if (record.type === 'conversation_event') {
				for (const event of projectConversation([{ ...record, id: record.conversation_event_id }])) {
					if (!saved.has(event.id)) saved.set(event.id, event)
					blocks.delete(event.id)
					retained.delete(event.id)
				}
				return true
			}
			if (!('conversation_event_id' in record) || saved.has(record.conversation_event_id))
				return record.type.endsWith('stop')
			const id = record.conversation_event_id
			let block = blocks.get(id)
			if (!block) {
				const base = { id, order: record.timestamp, parentToolUseId: null, state: 'partial' as const, text: '' }
				block = {
					event: record.type.startsWith('thinking')
						? { ...base, kind: 'thinking' }
						: { ...base, kind: 'message', role: 'assistant' },
					next: 0,
					pending: new Map(),
					started: false,
					lost: false,
				}
				blocks.set(id, block)
			}
			if (record.type.endsWith('block_start')) {
				// Replayed starts rebuild retained partials, never concatenate generations.
				if (block.lost) {
					block.event = { ...block.event, text: '' }
					block.next = 0
					block.pending.clear()
					block.lost = false
				}
				block.started = true
			}
			if ('delta_seq' in record && !block.lost && record.delta_seq >= block.next) {
				block.pending.set(record.delta_seq, record.content)
				let addition = ''
				while (block.pending.has(block.next)) {
					addition += block.pending.get(block.next)
					block.pending.delete(block.next++)
				}
				if (addition) block.event = { ...block.event, text: block.event.text + addition }
				if (
					block.pending.size > 1024 ||
					[...block.pending.values()].reduce((n, s) => n + Buffer.byteLength(s), 0) > 1024 * 1024
				) {
					block.pending.clear()
					block.lost = true
					coverage.live = 'degraded'
				}
			}
			return record.type.endsWith('stop')
		},
		state(): ConversationState {
			coverage.incomplete = blocks.size > 0
			return {
				events: [
					...saved.values(),
					...[...blocks.values()].map((b) => {
						const previous = retained.get(b.event.id)
						return previous && 'text' in previous && previous.text.startsWith(b.event.text)
							? previous
							: b.event
					}),
				].sort((a, b) => a.order - b.order || a.id.localeCompare(b.id)),
				coverage: { ...coverage },
			}
		},
	}
}

export async function followConversation(
	sessionId: string,
	history: (signal: AbortSignal, publish: (rows: ConversationRow[]) => void) => Promise<void>,
	live: LiveSource,
	publish: (state: ConversationState) => void,
	signal: AbortSignal,
	initial: SemanticEvent[] = [],
) {
	const model = conversationModel(initial)
	let timer: ReturnType<typeof setTimeout> | undefined
	const flush = () => {
		clearTimeout(timer)
		timer = undefined
		if (!signal.aborted) publish(model.state())
	}
	const schedule = () => {
		timer ??= setTimeout(flush, 50)
	}
	let startHistory!: () => void
	const attached = new Promise<void>((resolve) => {
		startHistory = resolve
	})
	const liveLoop = async () => {
		while (!signal.aborted) {
			const controller = new AbortController()
			const timeout = setTimeout(() => controller.abort(), 5000)
			try {
				await live(
					sessionId,
					AbortSignal.any([signal, controller.signal]),
					(record) => {
						if (!signal.aborted) {
							if (model.receive(record)) flush()
							else schedule()
						}
					},
					() => {
						clearTimeout(timeout)
						model.coverage.live = 'ready'
						startHistory()
						flush()
					},
				)
			} catch {
				if (!signal.aborted) {
					model.coverage.live = 'degraded'
					startHistory()
					flush()
				}
			} finally {
				clearTimeout(timeout)
				controller.abort()
			}
			if (!signal.aborted) await delay(1000, undefined, { signal })
		}
	}
	const historyLoop = async () => {
		await attached
		while (!signal.aborted) {
			try {
				await history(signal, (rows) => {
					if (!signal.aborted) {
						model.history(rows)
						flush()
					}
				})
			} catch {
				if (!signal.aborted) {
					model.coverage.history = 'degraded'
					flush()
				}
			}
			if (!signal.aborted) await delay(1000, undefined, { signal })
		}
	}
	const cancel = () => {
		clearTimeout(timer)
		startHistory()
	}
	signal.addEventListener('abort', cancel, { once: true })
	try {
		await Promise.all([liveLoop(), historyLoop()])
	} finally {
		cancel()
		signal.removeEventListener('abort', cancel)
	}
}
