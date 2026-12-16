import { ProtocolError, object, text } from '../protocol.ts'
import type { RequestDetail } from './attention.ts'

export interface RequestSource {
	get(id: string): RequestDetail | undefined
	resolve(
		request: RequestDetail,
		response: {
			action: 'approve' | 'deny' | 'answer'
			feedback?: string
			answers?: { selections: string[]; text: string }[]
		},
	): Promise<'resolved' | 'rejected'>
}

export function createRequests(source: RequestSource) {
	const outcomes = new Map<string, string>()
	function get(input: unknown) {
		const params = object(input)
		const request = source.get(text(params.requestId))
		if (!request || request.revision !== text(params.revision))
			throw new ProtocolError(
				-32004,
				'This request changed or is no longer pending. Open it again before responding.',
			)
		return request
	}
	return {
		inspect: (input: unknown) => get(input),
		async respond(input: unknown) {
			const request = get(input),
				params = object(input)
			const action = text(params.action)
			if (
				!['approve', 'deny', 'answer'].includes(action) ||
				(action === 'answer' && request.requestKind !== 'question') ||
				(request.requestKind === 'question' && action !== 'answer')
			)
				throw new ProtocolError(-32602, 'Choose a response to this request')
			let feedback: string | undefined
			if (params.feedback !== undefined) {
				if (typeof params.feedback !== 'string') throw new ProtocolError(-32602, 'Enter feedback as text')
				feedback = params.feedback
			}
			let answers: { selections: string[]; text: string }[] | undefined
			if (action === 'answer') {
				if (request.questions.length === 0) {
					if (!feedback?.trim()) throw new ProtocolError(-32602, 'Enter your answer')
				} else {
					if (!Array.isArray(params.answers) || params.answers.length !== request.questions.length)
						throw new ProtocolError(-32602, 'Answer each question')
					answers = params.answers.map((value, index) => {
						const answer = object(value),
							question = request.questions[index]
						if (!question) throw new ProtocolError(-32602, 'Answer each question')
						if (
							!Array.isArray(answer.selections) ||
							answer.selections.some(
								(label) =>
									typeof label !== 'string' ||
									!question.options.some((option) => option.label === label),
							) ||
							new Set(answer.selections).size !== answer.selections.length ||
							(!question.multiSelect && answer.selections.length > 1) ||
							typeof answer.text !== 'string' ||
							(answer.selections.length > 0 && answer.text !== '') ||
							(answer.selections.length === 0 && !answer.text.trim())
						)
							throw new ProtocolError(-32602, 'Choose an option or enter your own answer')
						return { selections: answer.selections as string[], text: answer.text }
					})
				}
			}
			const key = `${request.id}:${request.revision}`
			if (outcomes.has(key)) return { outcome: outcomes.get(key) }
			outcomes.set(key, 'pending')
			try {
				const outcome = await source.resolve(request, {
					action: action as 'approve' | 'deny' | 'answer',
					feedback,
					answers,
				})
				if (outcome === 'rejected') outcomes.delete(key)
				else outcomes.set(key, outcome)
				return { outcome }
			} catch {
				outcomes.set(key, 'unknown')
				return { outcome: 'unknown' }
			}
		},
	}
}
