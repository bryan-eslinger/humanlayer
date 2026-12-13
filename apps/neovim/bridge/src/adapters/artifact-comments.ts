import { ArtifactCommentAnchorSchema } from '../../../../../packages/db/src/zodschemas/artifact-comment-anchor.ts'
import { formatAllThreadsForLlm } from '../../../../../packages/ui/src/lib/comment-utils.ts'
import type { ArtifactCommentSource, ArtifactThread } from '../services/artifacts.ts'
import { apiClient } from './api.ts'
import type { Config } from './config.ts'

export function exportArtifactThreads(rows: ArtifactThread[]) {
	const open = rows.filter((row) => !row.deleted && !row.resolved && !row.rootId)
	return {
		threadIds: open.map((row) => row.id),
		text: open
			.map((root) =>
				formatAllThreadsForLlm({
					artifactFilename: root.fileName,
					threads: [
						{
							markdownContext: {
								previousMarkdown: root.previous,
								currentMarkdown: root.quote,
								nextMarkdown: root.next,
							},
							rootComment: { id: root.id, contentText: root.text, createdByUserId: root.author },
							replies: rows
								.filter((row) => row.rootId === root.id && !row.deleted)
								.map((row) => ({ id: row.id, contentText: row.text, createdByUserId: row.author })),
						},
					],
				}),
			)
			.join('\n\n'),
	}
}

export function artifactCommentSource(config: Config, token: () => Promise<string>): ArtifactCommentSource {
	const client = async () => apiClient(config.apiOrigin, await token())
	const options = () => ({ signal: AbortSignal.timeout(18_000) })
	return {
		async list(taskId, signal) {
			const api = await client(),
				rows: ArtifactThread[] = []
			for (let offset = 0; ; offset += 1000) {
				const page = await api.sync.v2.artifactComments(
					{
						where: { type: 'comparison', field: ['task_id'], operator: 'eq', value: taskId },
						limit: 1000,
						offset,
					},
					{ signal: signal ? AbortSignal.any([signal, options().signal]) : options().signal },
				)
				for (const row of page.rows)
					if (row.task_id === taskId) {
						const anchor = ArtifactCommentAnchorSchema.safeParse(row.anchor_json)
						rows.push({
							id: row.id,
							artifactId: row.artifact_id,
							fileName: row.artifact_id,
							rootId: row.reply_to_comment_id,
							text: row.content_text,
							quote: anchor.success ? anchor.data.selectedText : row.commented_upon_block_text,
							previous: anchor.success ? anchor.data.start.previousBlockText : row.previous_block_text,
							next: anchor.success ? anchor.data.end.nextBlockText : row.next_block_text,
							resolved: row.is_resolved,
							deleted: row.is_deleted,
							author: row.created_by_user_id ?? row.anonymous_guest_name ?? 'Reviewer',
						})
					}
				if (page.rows.length < 1000) return rows
			}
		},
		create: async (input) => (await client()).comments.create(input, options()),
		resolve: async (input) => (await client()).comments.resolve(input, options()),
	}
}
