import { DiffCommentAnchorSchema } from '../../../../../packages/db/src/zodschemas/diff-comment-anchor.ts'
import type { ProjectableDiffComment } from '../../../../../packages/ui/src/lib/diff-review/project-diff-comments.ts'
import type { ReviewSource } from '../services/reviews.ts'
import { apiClient } from './api.ts'
import type { Config } from './config.ts'
import { feedbackRecipients } from './feedback.ts'
import { sessionSource } from './sessions.ts'

export function reviewSource(config: Config, token: () => Promise<string>, accountId: string): ReviewSource {
	const client = async () => apiClient(config.apiOrigin, await token())
	const options = () => ({ signal: AbortSignal.timeout(18_000) })
	const sessions = sessionSource(config, token)
	return {
		async list(taskId, signal) {
			const api = await client(),
				rows: ProjectableDiffComment[] = []
			for (let offset = 0; ; offset += 1000) {
				const page = await api.sync.v2.diffComments(
					{
						where: { type: 'comparison', field: ['task_id'], operator: 'eq', value: taskId },
						limit: 1000,
						offset,
					},
					{ signal: signal ? AbortSignal.any([signal, options().signal]) : options().signal },
				)
				rows.push(
					...page.rows
						.filter((row) => row.task_id === taskId)
						.map((row) => ({
							...row,
							created_at: BigInt(row.created_at),
							updated_at: BigInt(row.updated_at),
							anchor_json:
								row.anchor_json == null
									? null
									: DiffCommentAnchorSchema.parse(
											typeof row.anchor_json === 'string'
												? JSON.parse(row.anchor_json)
												: row.anchor_json,
										),
						})),
				)
				if (page.rows.length < 1000) return rows
			}
		},
		create: async (input) => (await client()).diffComments.create(input, options()),
		reply: async (input) => (await client()).diffComments.reply(input, options()),
		resolve: async (input) => (await client()).diffComments.resolve(input, options()),
		recipients: feedbackRecipients(config, token, accountId),
		send: (input) => sessions.send(input),
	}
}
