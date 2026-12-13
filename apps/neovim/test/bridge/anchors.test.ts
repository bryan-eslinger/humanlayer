import assert from 'node:assert/strict'
import test from 'node:test'

import type { Session } from '../../../../packages/db/src/tables/sessions.ts'
import { reviewRecipient } from '../../bridge/src/adapters/feedback.ts'
import { frozenAnchor } from '../../bridge/src/services/reviews.ts'

test('old/new line and range anchors preserve CRLF/BOM text and bound excerpts; empty sides cannot anchor', () => {
	const comparison = {
		handle: 'handle',
		taskId: 'task',
		repoId: 'repo',
		path: 'a',
		versionId: 'v',
		oldHash: 'old',
		newHash: 'new',
	}
	for (const side of ['old', 'new']) {
		const anchor = frozenAnchor(comparison, '\uFEFFone\r\ntwo\r\n', { side, start: 1, end: 2 }, '')
		assert.equal(anchor.selectedDiff, side === 'old' ? '-one\n-two' : '+one\n+two')
		assert.equal(anchor.sourceVersionId, undefined)
		assert.equal(anchor.end.line, 2)
	}
	assert.throws(() => frozenAnchor(comparison, '', { side: 'new', start: 1, end: 1 }, ''))
	assert.throws(() => frozenAnchor(comparison, 'one\n', { side: 'old', start: 1, end: 2 }, ''))
	assert.throws(() => frozenAnchor(comparison, 'one\n', { side: 'old', start: 0, end: 1 }, ''))
	const excerpt =
		frozenAnchor(comparison, '\u{1F600}'.repeat(10000), { side: 'new', start: 1, end: 1 }, '').selectedDiff ?? ''
	assert(excerpt.length <= 8192 && excerpt.length > 8000 && excerpt.isWellFormed())
	assert.equal(
		frozenAnchor(comparison, 'one\ntwo\n', { side: 'new', start: 2, end: 2 }, 'changed\ntwo\n').selectedDiff,
		' two',
	)
})
test('recipient eligibility follows creator/task-edit or active collaborator grant and supported status', () => {
	const row = {
		id: 's',
		task_id: 'task',
		summary: 'Session',
		created_by: 'user',
		archived: false,
		status: 'running',
		last_activity_at: 9n,
		created_at: 1n,
		updated_at: 10n,
		multiplayer_prompting_user_ids: ['user'],
		multiplayer_prompting_started_at: 5n,
		multiplayer_prompting_expires_at: 20n,
	} as Session
	assert.equal(reviewRecipient(row, 'user', true, false, 10).eligible, true)
	assert.equal(reviewRecipient(row, 'user', true, false, 10).activity, 10)
	assert.equal(reviewRecipient(row, 'user', false, true, 10).eligible, false)
	assert.equal(reviewRecipient({ ...row, created_by: 'other' }, 'user', true, true, 10).eligible, true)
	assert.equal(reviewRecipient({ ...row, created_by: 'other' }, 'user', true, true, 20).eligible, false)
	for (const status of ['draft', 'launching', 'resuming', 'interrupt_requested'] as const)
		assert.equal(reviewRecipient({ ...row, status }, 'user', true, true, 10).eligible, false)
	assert.equal(reviewRecipient({ ...row, archived: true }, 'user', true, true, 10).eligible, false)
})
