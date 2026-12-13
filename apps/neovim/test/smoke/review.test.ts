import assert from 'node:assert/strict'

export function verifyReview(events: string[]) {
	assert.equal(events.filter((event) => event.startsWith('review-create:')).length, 2)
	assert.equal(events.filter((event) => event.startsWith('review-send:')).length, 2)
	assert.equal(events.filter((event) => event === 'review-resolve:true').length, 1)
	assert.equal(events.filter((event) => event === 'review-resolve:false').length, 1)
	assert.equal(events.filter((event) => event === 'review-reply').length, 1)
}
