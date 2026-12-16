import assert from 'node:assert/strict'
import { test } from 'node:test'
import { setTimeout as delay, setImmediate } from 'node:timers/promises'

import type { StreamEvent } from '@humanlayer/streams/events'

import { conversationChanges, conversationTransfer } from '../../bridge/src/services/conversation-transfer.ts'
import {
	conversationModel,
	followConversation,
	type ConversationState,
} from '../../bridge/src/services/conversation.ts'
import { createSessions, type SessionEvent } from '../../bridge/src/services/sessions.ts'

const start = (id = 'live') => ({
	id: `start-${id}`,
	type: 'text_block_start' as const,
	session_id: 's',
	message_seq: 1,
	timestamp: 10,
	block_seq: 0,
	conversation_event_id: id,
})
const delta = (seq: number, content: string, id = 'live'): StreamEvent => ({
	...start(id),
	id: `delta-${id}-${seq}`,
	type: 'text_delta',
	delta_seq: seq,
	content,
})
const text = (state: ConversationState) => state.events.map((e) => ('text' in e ? e.text : '')).join('|')

test('history/live overlap deduplicates out-of-order deltas and persisted handoff wins late replay', () => {
	const model = conversationModel()
	model.receive(delta(1, '世界'))
	model.receive(start())
	model.history([{ id: 'older', event_type: 'message', content: 'history', created_at: 1 }])
	model.receive(delta(0, 'é'))
	model.receive(delta(0, 'é'))
	model.receive(delta(1, '世界'))
	assert.equal(text(model.state()), 'history|é世界')
	assert.equal(model.state().coverage.incomplete, true)
	model.history([{ id: 'live', event_type: 'message', content: 'canonical correction', created_at: 10 }])
	model.receive(delta(2, 'late'))
	assert.equal(text(model.state()), 'history|canonical correction')
	assert.equal(model.state().events.filter((e) => e.id === 'live').length, 1)
	assert.equal(model.state().coverage.incomplete, false)
})

test('gaps, retained partials, and completed nested canonical events never imply recovered tokens', () => {
	const first = conversationModel()
	first.receive(start())
	first.receive(delta(0, 'retained'))
	first.receive(delta(2, 'missing middle'))
	const resumed = conversationModel(first.state().events)
	resumed.history([])
	assert.equal(text(resumed.state()), 'retained')
	assert.equal(resumed.state().events[0]?.state, 'partial')
	assert.equal(resumed.state().coverage.incomplete, true)
	resumed.history([
		{ id: 'live', event_type: 'message', content: 'child result', created_at: 10, parent_tool_use_id: 'parent' },
	])
	assert.equal(resumed.state().events[0]?.parentToolUseId, 'parent')
	assert.equal(resumed.state().events.length, 1)
})

test('bounded out-of-order backlog reports degradation without fabricating missing text', () => {
	const model = conversationModel()
	model.receive(start())
	model.receive(delta(100, 'x'.repeat(1024 * 1024 + 1)))
	assert.equal(model.state().coverage.live, 'degraded')
	assert.equal(text(model.state()), '')
	assert.equal(model.state().coverage.incomplete, true)
})

test('append patches address prior UTF-8 byte length; persisted correction uses replacement', () => {
	const model = conversationModel()
	model.receive(start())
	model.receive(delta(0, 'é'))
	const before = model.state().events
	model.receive(delta(1, '世界'))
	assert.deepEqual(conversationChanges(before, model.state().events), [
		{ kind: 'append', id: 'live', expectedBytes: 2, text: '世界' },
	])
	model.history([{ id: 'live', event_type: 'message', content: 'corrected', created_at: 10 }])
	assert.equal(conversationChanges(before, model.state().events)[0]?.kind, 'message')
	assert.equal(
		[...conversationTransfer(conversationChanges(before, model.state().events), 'changes')][0]?.kind,
		'begin',
	)
})

test('reader attaches before history; arrivals during fetch batch at 50 ms and cancellation silences callbacks', async () => {
	const controller = new AbortController(),
		updates: ConversationState[] = [],
		times: number[] = []
	let receive!: (event: StreamEvent) => void,
		history!: (rows: Record<string, unknown>[]) => void,
		attached = false
	const untilAbort = (signal: AbortSignal) =>
		new Promise<void>((resolve) => signal.addEventListener('abort', () => resolve(), { once: true }))
	const running = followConversation(
		's',
		async (signal, publish) => {
			assert(attached)
			history = publish
			await untilAbort(signal)
		},
		async (_, signal, callback, ready) => {
			receive = callback
			attached = true
			ready()
			receive(start())
			receive(delta(0, 'before history'))
			await untilAbort(signal)
		},
		(state) => {
			updates.push(state)
			times.push(performance.now())
		},
		controller.signal,
	)
	await setImmediate()
	history([{ id: 'old', event_type: 'message', content: 'saved', created_at: 1 }])
	const count = updates.length
	for (let i = 1; i <= 500; i++) receive(delta(i, 'é'.repeat(1000)))
	assert.equal(updates.length, count)
	await delay(65)
	assert.equal(updates.length, count + 1)
	assert(text(updates.at(-1)!).endsWith('é'.repeat(500000)))
	assert(times.at(-1)! - times[count - 1]! >= 45)
	controller.abort()
	await running
	const final = updates.length
	receive(delta(501, 'after cancel'))
	history([])
	await delay(60)
	assert.equal(updates.length, final)
})

test('reconnect and source failure retain partials; history catches up independently', async () => {
	const controller = new AbortController(),
		states: ConversationState[] = []
	let attempts = 0
	const running = followConversation(
		's',
		async (signal, publish) => {
			publish([])
			await new Promise<void>((resolve) => signal.addEventListener('abort', () => resolve(), { once: true }))
		},
		async (_, signal, receive, ready) => {
			attempts++
			ready()
			if (attempts === 1) {
				receive(start())
				receive(delta(0, 'unfinished'))
				throw new Error('disconnect')
			}
			await new Promise<void>((resolve) => signal.addEventListener('abort', () => resolve(), { once: true }))
		},
		(state) => states.push(state),
		controller.signal,
	)
	await delay(1100)
	assert.equal(attempts, 2)
	assert(states.some((s) => s.coverage.live === 'degraded' && text(s) === 'unfinished'))
	assert.equal(states.at(-1)?.coverage.incomplete, true)
	controller.abort()
	await running
})

test('slow publication holds one transfer and coalesces large incoming states without interleaving', async () => {
	let publish!: (rows: Record<string, unknown>[]) => void, release!: () => void
	const events: SessionEvent[] = []
	let blocked = true
	const service = createSessions(
		{
			follow: async (_, _signal, callback) => {
				publish = callback
				callback([{ id: 'e', event_type: 'message', content: 'é'.repeat(200000) }])
			},
			send: async () => ({ kind: 'continued' }),
		},
		(event) => {
			events.push(event)
			if (blocked) {
				blocked = false
				return new Promise<void>((resolve) => {
					release = resolve
				})
			}
		},
		(error) => {
			throw error
		},
	)
	service.open({ sessionId: 's' })
	await setImmediate()
	assert.equal(events.length, 1)
	for (let i = 0; i < 100; i++) publish([{ id: 'e', event_type: 'message', content: `latest-${i}` }])
	assert.equal(events.length, 1)
	release()
	await setImmediate()
	const begins = events.filter((e) => e.kind === 'begin')
	assert.equal(begins.length, 2)
	assert.equal(events.filter((e) => e.kind === 'commit').length, 2)
	assert.equal(events.at(-1)?.kind, 'commit')
	assert(events.some((e) => e.kind === 'chunk' && e.data.includes('latest-99')))
	service.closeAll()
})
