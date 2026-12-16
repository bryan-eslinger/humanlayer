import assert from 'node:assert/strict'

export function verifyLaunch(events: string[]) {
	const workflow = events.filter((event) => event.startsWith('workflow-create:'))
	assert.equal(workflow.length, 2, 'Only explicit workflow writes launch, including one lost response')
	assert.equal(workflow.filter((event) => event.startsWith('workflow-create:directory:')).length, 1)
	assert.equal(workflow.filter((event) => event.startsWith('workflow-create:project:')).length, 1)
	assert.equal(new Set(workflow).size, 2, 'Sibling reuse and editor restart never replay a workflow launch')
	const writes = events.filter((event) => event.startsWith('create:'))
	assert.equal(writes.length, 3, 'Each explicit launch is dispatched once, including the lost response')
	assert.equal(new Set(writes).size, 3, 'Stable launch identities are never replayed')
	for (const write of writes) {
		const sessionId = write.split(':')[2]
		assert(events.includes(`session-open:${sessionId}`), 'Every confirmed or reconciled launch opens its session')
	}
}
