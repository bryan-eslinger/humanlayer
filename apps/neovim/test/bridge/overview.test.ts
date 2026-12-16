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

test('destination metadata retains status, activity, and ordering without leaking event bodies or launch state', () => {
	const entities = normalize(
		[{ id: 'p', name: 'Project', archived: false }],
		[{ id: 't', name: 'Task', archived: false, resource_owner_user_id: 'user', project_id: 'p' }],
		[
			{
				id: 's',
				task_id: 't',
				host_id: 'h',
				title: 'Session',
				archived: false,
				status: 'lost',
				summary: 'Inspecting navigation',
				last_activity_at: '1234',
				content: 'Private event body',
				tool_input: { token: 'not-navigation-metadata' },
			},
		],
		'user',
	)
	assert.deepEqual(
		entities.find((entity) => entity.kind === 'session'),
		{
			kind: 'session',
			id: 's',
			taskId: 't',
			hostId: 'h',
			name: 'Session',
			status: 'Stalled',
			activity: 'Inspecting navigation',
			lastActivityAt: 1234,
		},
	)
	assert(!JSON.stringify(entities).includes('Private event body'))
	assert(!JSON.stringify(entities).includes('not-navigation-metadata'))
})

test('normalization keeps all eligible tasks, multiple sessions, fallback projects, and labels', () => {
	const tasks = Array.from({ length: 8 }, (_, i) => ({
		id: `t${i}`,
		name: `Task ${i}`,
		archived: false,
		resource_owner_user_id: 'user',
		project_id: i % 2 ? 'p' : null,
	}))
	const result = normalize(
		[{ id: 'p', name: 'Project', archived: false }],
		[...tasks, { id: 'archive', archived: true }],
		[
			{ id: 's1', task_id: 't1', status: 'ready_for_input', host_id: 'h1', archived: false },
			{ id: 's2', task_id: 't1', status: 'running', host_id: 'h2', archived: false },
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
		{
			id: 'participated',
			name: 'Participated',
			archived: false,
			is_draft: false,
			resource_owner_user_id: 'teammate',
		},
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

test('native and string archive/draft flags preserve ownership and participation scope', () => {
	for (const archived of [false, 'false', true, 'true']) {
		for (const is_draft of [false, 'false', true, 'true']) {
			for (const owned of [false, true]) {
				for (const participated of [false, true]) {
					const result = normalize(
						[{ id: 'p', name: 'Project', archived }],
						[
							{
								id: 't',
								name: 'Task',
								project_id: 'p',
								archived,
								is_draft,
								resource_owner_user_id: owned ? 'user' : 'other',
							},
						],
						[
							{
								id: 's',
								task_id: 't',
								host_id: 'h',
								archived,
								created_by: participated ? 'user' : 'other',
							},
						],
						'user',
					)
					const active = archived === false || archived === 'false'
					const nonDraft = is_draft === false || is_draft === 'false'
					const visible = active && (owned || (nonDraft && participated))
					assert.deepEqual(
						result.map((entity) => entity.id),
						[...(active ? ['p'] : []), ...(visible ? ['t', 's'] : [])],
						JSON.stringify({ archived, is_draft, owned, participated }),
					)
				}
			}
		}
	}
})

test('session archive flags are independent of task archive flags and participation', () => {
	for (const archived of [false, 'false', true, 'true']) {
		const result = normalize(
			[],
			[{ id: 't', name: 'Task', archived: 'false', is_draft: 'false', resource_owner_user_id: 'other' }],
			[{ id: 's', task_id: 't', host_id: 'h', archived, created_by: 'user' }],
			'user',
		)
		assert.deepEqual(
			result.map((entity) => entity.id),
			archived === false || archived === 'false' ? ['t', 's'] : ['t'],
		)
	}
})

test('unknown archive values and non-owner draft values never grant visibility', () => {
	for (const value of [
		undefined,
		null,
		'',
		'FALSE',
		'TRUE',
		' false ',
		'0',
		'1',
		'f',
		't',
		0,
		1,
		[],
		{},
		'invalid',
	]) {
		const task = { id: 't', name: 'Task', archived: false, is_draft: false, resource_owner_user_id: 'user' }
		const session = { id: 's', task_id: 't', host_id: 'h', archived: false, created_by: 'user' }
		assert.deepEqual(
			normalize(
				[{ id: 'p', name: 'Project', archived: value }],
				[{ ...task, archived: value }],
				[session],
				'user',
			),
			[],
		)
		assert.deepEqual(
			normalize([], [task], [{ ...session, archived: value }], 'user').map((entity) => entity.id),
			['t'],
		)
		assert.deepEqual(
			normalize([], [{ ...task, resource_owner_user_id: 'other', is_draft: value }], [session], 'user'),
			[],
		)
		assert.deepEqual(
			normalize([], [{ ...task, is_draft: value }], [session], 'user').map((entity) => entity.id),
			['t', 's'],
		)
	}
})

test('string flags from shape snapshots and partial updates are normalized before overview events', async () => {
	const original = globalThis.fetch
	const batches = [
		[
			{
				key: 't',
				value: { id: 't', name: 'Task', archived: 'false', is_draft: 'false', resource_owner_user_id: 'other' },
				headers: { operation: 'insert' },
			},
			{ headers: { control: 'up-to-date' } },
		],
		[{ key: 't', value: { is_draft: 'true' }, headers: { operation: 'update' } }],
		[{ key: 't', value: { is_draft: false }, headers: { operation: 'update' } }],
		[{ key: 't', value: { archived: 'true' }, headers: { operation: 'update' } }],
		[{ key: 't', value: { archived: false }, headers: { operation: 'update' } }],
	]
	globalThis.fetch = (async (_url, _options) => new Response(JSON.stringify(batches.shift()))) as typeof fetch
	const events: OverviewEvent[] = []
	const shape = new Shape('https://sync.example/v2/tasks')
	const sessions = [{ id: 's', task_id: 't', host_id: 'h', archived: 'false', created_by: 'user' }]
	const service = createOverview(
		{
			async follow(signal, publish) {
				while (batches.length) {
					await shape.poll('test-token', signal)
					publish(normalize([], shape.current(), sessions, 'user'))
				}
			},
		},
		(event) => events.push(event),
		(error) => {
			throw error
		},
	)
	try {
		service.subscribe()
		await setImmediate()
		assert.deepEqual(
			events.map((event) => event.kind),
			['snapshot', 'remove', 'remove', 'upsert', 'upsert', 'remove', 'remove', 'upsert', 'upsert'],
		)
		assert.deepEqual(events[0].kind === 'snapshot' && events[0].entities.map((entity) => entity.id), ['t', 's'])
		assert.deepEqual(
			events.map((event) => event.seq),
			[1, 2, 3, 4, 5, 6, 7, 8, 9],
		)
	} finally {
		service.close()
		globalThis.fetch = original
	}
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
