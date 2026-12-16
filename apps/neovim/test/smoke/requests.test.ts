import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'

export async function verifyRequests(events: string[], state: string) {
	assert.equal(events.filter((event) => event === 'respond:request-1:answer').length, 1)
	assert.equal(events.filter((event) => event === 'respond:request-lost:answer').length, 1)
	assert.equal(events.filter((event) => event.startsWith('respond:request-feedback:')).length, 0)
	const payloads = (await readFile(join(state, 'request-payloads.jsonl'), 'utf8'))
		.trim()
		.split('\n')
		.map((line) => JSON.parse(line))
	assert.deepEqual(payloads, [
		{
			id: 'request-1',
			response: { action: 'answer', answers: [{ selections: ['Unit', 'Integration'], text: '' }] },
		},
		{ id: 'request-lost', response: { action: 'answer', answers: [{ selections: [], text: 'Response loss' }] } },
	])
}
