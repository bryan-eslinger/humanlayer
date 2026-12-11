import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { test } from 'node:test'
import { setImmediate } from 'node:timers/promises'

import { normalize } from '../../bridge/src/adapters/overview.ts'
import { Shape } from '../../bridge/src/adapters/shapes.ts'
import type { Entity, OverviewEvent } from '../../bridge/src/protocol.ts'
import { createOverview } from '../../bridge/src/services/overview.ts'

const fixture = JSON.parse(
	await readFile(new URL('../fixtures/protocol/overview.json', import.meta.url), 'utf8'),
) as OverviewEvent & { entities: Entity[] }

test('normalization keeps all eligible tasks, multiple sessions, fallback projects, and labels', () => {
	const tasks = Array.from({ length: 8 }, (_, i) => ({
		id: `t${i}`,
		name: `Task ${i}`,
		archived: false,
		resource_owner_user_id: 'user',
		project_id: i % 2 ? 'p' : null,
	}))
	const result = normalize(
		[{ id: 'p', name: 'Project' }],
		[...tasks, { id: 'archive', archived: true }],
		[
			{ id: 's1', task_id: 't1', status: 'ready_for_input', host_id: 'h1' },
			{ id: 's2', task_id: 't1', status: 'running', host_id: 'h2' },
			{ id: 's3', task_id: 'archive' },
		],
		'user',
	)
	assert.equal(result.filter((e) => e.kind === 'task').length, 8)
	assert.deepEqual(
		result.filter((e) => e.kind === 'session').map((e) => e.kind === 'session' && e.status),
		['Idle', 'Running'],
	)
})

test('user scope excludes teammate tasks and private drafts but includes participated tasks', () => {
	const tasks = [
		{ id: 'mine', name: 'Mine', archived: false, resource_owner_user_id: 'user' },
		{ id: 'participated', name: 'Participated', archived: false, resource_owner_user_id: 'teammate' },
		{ id: 'theirs', name: 'Theirs', archived: false, resource_owner_user_id: 'teammate' },
		{ id: 'private', name: 'Private', archived: false, is_draft: true, resource_owner_user_id: 'teammate' },
	]
	const sessions = ['participated', 'private'].map((task_id) => ({
		id: task_id,
		task_id,
		created_by: 'user',
		archived: true,
	}))
	assert.deepEqual(
		normalize([], tasks, sessions, 'user').map((entity) => entity.id),
		['mine', 'participated'],
	)
})

test('one owned follower; ordered snapshot/upserts/removals; stale publishers ignored after restart', async () => {
	const followers: Array<{ signal: AbortSignal; publish: (entities: Entity[]) => void }> = []
	const events: OverviewEvent[] = []
	const service = createOverview(
		{
			follow: async (signal, publish) => {
				followers.push({ signal, publish })
			},
		},
		(event) => events.push(event),
		(error) => {
			throw error
		},
	)
	const first = service.subscribe()
	await setImmediate()
	followers[0].publish(fixture.entities)
	followers[0].publish(
		fixture.entities.filter((e) => e.id !== 't2').map((e) => (e.id === 't1' ? { ...e, name: 'Renamed' } : e)),
	)
	assert.deepEqual(
		events.map((e) => e.kind),
		['snapshot', 'remove', 'upsert'],
	)
	assert.deepEqual(
		events.map((e) => e.seq),
		[1, 2, 3],
	)
	const second = service.subscribe()
	assert.notEqual(first.generation, second.generation)
	assert.equal(followers[0].signal.aborted, true)
	await setImmediate()
	followers[0].publish([])
	assert.equal(events.length, 3)
	followers[1].publish([])
	assert.equal(events[3].kind, 'snapshot')
	assert.equal(events[3].seq, 1)
	service.close()
	assert.equal(followers[1].signal.aborted, true)
})

test('shape merges partial updates and resets deleted rows on rotation', async () => {
	const original = globalThis.fetch
	const batches = [
		new Response(
			JSON.stringify([
				{ key: 'a', value: { id: 'a', name: 'First', archived: false }, headers: { operation: 'insert' } },
				{ headers: { control: 'up-to-date' } },
			]),
			{ headers: { 'electric-offset': '1', 'electric-handle': 'old' } },
		),
		new Response(JSON.stringify([{ key: 'a', value: { name: 'Renamed' }, headers: { operation: 'update' } }])),
		new Response('', { status: 409, headers: { 'electric-handle': 'new' } }),
		new Response(JSON.stringify([{ headers: { control: 'up-to-date' } }])),
	]
	globalThis.fetch = (async (_url, options) => {
		assert.deepEqual(options?.headers, { Authorization: 'Bearer private' })
		return batches.shift() as Response
	}) as typeof fetch
	try {
		const shape = new Shape('https://sync.example/v2/tasks')
		const signal = new AbortController().signal
		await shape.poll('private', signal)
		assert.equal(shape.ready, true)
		await shape.poll('private', signal)
		assert.deepEqual(shape.current(), [{ id: 'a', name: 'Renamed', archived: false }])
		await shape.poll('private', signal)
		assert.equal(shape.ready, false)
		await shape.poll('private', signal)
		assert.deepEqual(shape.current(), [])
	} finally {
		globalThis.fetch = original
	}
})
