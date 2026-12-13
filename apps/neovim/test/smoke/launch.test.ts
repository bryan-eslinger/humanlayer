import assert from 'node:assert/strict'

export function verifyLaunch(events: string[]) {
	const writes = events.filter((event) => event.startsWith('create:'))
	assert.equal(writes.length, 3, 'Each explicit launch is dispatched once, including the lost response')
	assert.equal(new Set(writes).size, 3, 'Stable launch identities are never replayed')
	for (const write of writes) {
		const sessionId = write.split(':')[2]
		assert(events.includes(`session-open:${sessionId}`), 'Every confirmed or reconciled launch opens its session')
	}
}
