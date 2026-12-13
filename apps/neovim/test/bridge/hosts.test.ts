import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { test } from 'node:test'

import { hostSource } from '../../bridge/src/adapters/hosts.ts'
import { hostFreshness, projectHost } from '../../bridge/src/services/hosts.ts'
import { config } from './task-fixture.ts'

test('host projection matches the shared Lua protocol fixture', async () => {
	const expected = JSON.parse(await readFile(new URL('../fixtures/protocol/host.json', import.meta.url), 'utf8'))
	assert.deepEqual(
		projectHost({
			host_id: 'chosen',
			host_name: 'Chosen host',
			status: 'online',
			stats: {
				capturedAt: 1000,
				cpuPct: 0,
				memUsedBytes: 1024,
				memTotalBytes: 2048,
				activeSessionIds: ['s1', 'unavailable'],
				sessionCount: 105,
			},
		}),
		expected,
	)
})

test('host telemetry never substitutes zero; stale boundary, offline, JSON stats and capped IDs', () => {
	const empty = projectHost({ host_id: 'host', status: 'online' })
	assert.equal(hostFreshness(empty), 'unavailable')
	assert.equal(empty.cpuPct, null)
	assert.equal(empty.diskFreeBytes, null)
	const sampled = projectHost({
		host_id: 'host',
		status: 'online',
		stats: JSON.stringify({
			capturedAt: 1000,
			cpuPct: 0,
			memUsedBytes: 1,
			memTotalBytes: 2,
			sessionCount: 102,
			activeSessionIds: Array.from({ length: 100 }, (_, i) => `s${i}`),
		}),
	})
	assert.equal(sampled.partial, true)
	assert.equal(hostFreshness(sampled, 60999), 'fresh')
	assert.equal(hostFreshness(sampled, 61000), 'stale')
	assert.equal(hostFreshness({ ...sampled, online: false }, 1001), 'offline')
	assert.equal(sampled.cpuPct, 0)
	assert.equal(sampled.diskFreeBytes, null)
	assert.equal(projectHost({ host_id: 'host', stats: 'invalid' }).capturedAt, null)
	assert.equal(projectHost({ host_id: 'host', stats: { cpuPct: -1, diskFreeBytes: '0' } }).diskFreeBytes, null)
})

test('host adapter is scoped to the verified user and aborts its follower', async () => {
	const original = globalThis.fetch,
		controller = new AbortController()
	let calls = 0
	globalThis.fetch = (async (input: RequestInfo | URL, init?: RequestInit) => {
		const request = new Request(input, init)
		calls++
		assert.match(request.url, /\/sync\/onlineHosts$/)
		assert.equal(request.headers.get('Authorization'), 'Bearer test-token')
		assert.deepEqual(JSON.parse(await request.text()).where, {
			type: 'comparison',
			field: ['user_id'],
			operator: 'eq',
			value: 'user',
		})
		return Response.json({
			rows: [
				{ host_id: 'mine', user_id: 'user', status: 'online' },
				{ host_id: 'other', user_id: 'another', status: 'online' },
			],
		})
	}) as typeof fetch
	try {
		await assert.rejects(
			hostSource(config, async () => 'test-token', 'user').follow(controller.signal, (hosts) => {
				assert.equal(hosts.length, 1)
				assert.equal(hosts[0]?.id, 'mine')
				controller.abort()
			}),
			{ name: 'AbortError' },
		)
		assert.equal(calls, 1)
	} finally {
		globalThis.fetch = original
	}
})
