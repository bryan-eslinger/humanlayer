import assert from 'node:assert/strict'
import test from 'node:test'

import { formatAllThreadsForLlm } from '../../../../packages/ui/src/lib/comment-utils.ts'
import { exportArtifactThreads } from '../../bridge/src/adapters/artifact-comments.ts'
import { quotePlacement, quotedSelection, visualArtifact } from '../../bridge/src/services/artifacts.ts'

test('raw byte selections preserve quoted context without inventing block fingerprints', () => {
	const selection = quotedSelection('\uFEFFfirst\r\nλ text\r\nlast', 6, 13)
	assert.equal(selection.quote, 'λ text')
	assert.equal(selection.previous, 'first\n')
	assert.equal(selection.next, '\nlast')
	assert.throws(() => quotedSelection('λ text', 1, 3))
	assert.throws(() => quotedSelection('x', -1, 1))
	assert.throws(() => quotedSelection('x', 0, 2))
	assert.match(quotePlacement('same\nsame', 'same'), /Ambiguous/)
	assert.match(quotePlacement('changed', 'same'), /Outdated/)
	assert.match(quotePlacement('one same line', 'same'), /Exact quoted text/)
	assert.match(quotePlacement('anything', null), /Artifact-level/)
	assert.equal(quotedSelection('\uFFFD valid replacement', 0, 3).quote, '\uFFFD')
	for (const fileName of ['mockup.html', 'image.png', 'diagram.svg', 'report.pdf', 'slides.pptx'])
		assert(visualArtifact({ id: 'a', taskId: 'task', fileName, contentType: '' }))
	for (const fileName of ['plan.md', 'data.json', 'readme.txt'])
		assert(!visualArtifact({ id: 'a', taskId: 'task', fileName, contentType: '' }))
})

test('artifact feedback uses the existing pure exporter grammar and preserves legacy quotes and replies', () => {
	const row = {
		id: '00000000-0000-7000-8000-000000000001',
		artifactId: 'artifact',
		fileName: 'plan.md',
		rootId: null,
		text: 'Check this',
		quote: '# Title',
		previous: null,
		next: 'Details',
		resolved: false,
		deleted: false,
		author: 'Reviewer',
	}
	const reply = { ...row, id: 'reply', rootId: row.id, text: 'Reply text' }
	const result = exportArtifactThreads([
		row,
		reply,
		{ ...row, id: 'resolved', resolved: true },
		{ ...row, id: 'deleted', deleted: true },
	])
	assert.deepEqual(result.threadIds, [row.id])
	assert.equal(
		result.text,
		formatAllThreadsForLlm({
			artifactFilename: 'plan.md',
			threads: [
				{
					markdownContext: { previousMarkdown: null, currentMarkdown: '# Title', nextMarkdown: 'Details' },
					rootComment: { id: row.id, contentText: row.text, createdByUserId: row.author },
					replies: [{ id: 'reply', contentText: reply.text, createdByUserId: reply.author }],
				},
			],
		}),
	)
	assert.match(result.text, /> \| # Title/)
	assert.match(result.text, /Reply text/)
})
