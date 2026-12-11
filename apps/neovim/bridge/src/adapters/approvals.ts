import type { RequestDetail } from '../services/attention.ts'
import type { RequestSource } from '../services/requests.ts'
import { apiClient } from './api.ts'
import type { Config } from './config.ts'

export function approvalSource(
	config: Config,
	token: () => Promise<string>,
	get: (id: string) => RequestDetail | undefined,
): RequestSource {
	return {
		get,
		async resolve(request, response) {
			let comment = response.feedback
			if (response.action === 'answer') {
				comment = response.answers
					? `The user answered your questions:\n\n${request.questions
							.map((question, index) => {
								const answer = response.answers?.[index]
								if (!answer) throw new Error('Missing question answer')
								return `${question.question}\n\u2192 ${[...answer.selections, answer.text].filter(Boolean).join(', ')}`
							})
							.join('\n\n')}`
					: response.feedback
			}
			try {
				const result = await apiClient(config.apiOrigin, await token()).approvals.resolve(
					{
						approvalId: request.id,
						decision: response.action === 'approve' ? 'approve' : 'deny',
						comment,
					},
					{ signal: AbortSignal.timeout(18_000) },
				)
				return result.success ? 'resolved' : 'rejected'
			} catch (error) {
				if (
					error &&
					typeof error === 'object' &&
					'status' in error &&
					[400, 401, 403, 404, 409, 422].includes(Number(error.status))
				)
					return 'rejected'
				throw error
			}
		},
	}
}
