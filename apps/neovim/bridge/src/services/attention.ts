import { createHash } from 'node:crypto'

import type { Entity } from '../protocol.ts'

export interface Question {
	question: string
	multiSelect: boolean
	options: { label: string; description: string }[]
}
export interface RequestDetail {
	id: string
	sessionId: string
	taskId: string
	revision: string
	requestKind: 'tool' | 'plan' | 'question'
	name: string
	details: string
	questions: Question[]
}

function record(value: unknown): Record<string, unknown> {
	return value !== null && typeof value === 'object' && !Array.isArray(value)
		? (value as Record<string, unknown>)
		: {}
}
function toolInput(value: unknown): unknown {
	if (typeof value !== 'string') return value
	// Electric serializes JSONB as text; native API rows are already decoded.
	try {
		return JSON.parse(value)
	} catch {
		return value
	}
}
function questions(value: unknown): Question[] {
	if (!Array.isArray(value) || value.length === 0) return []
	const result: Question[] = []
	for (const item of value) {
		const q = record(item)
		if (
			typeof q.question !== 'string' ||
			!q.question.trim() ||
			!Array.isArray(q.options) ||
			(q.multiSelect !== undefined && typeof q.multiSelect !== 'boolean')
		)
			return []
		const options: Question['options'] = []
		for (const item of q.options) {
			const option = record(item)
			if (
				typeof option.label !== 'string' ||
				!option.label.trim() ||
				(option.description !== undefined && typeof option.description !== 'string') ||
				options.some((existing) => existing.label === option.label)
			)
				return []
			options.push({
				label: option.label,
				description: typeof option.description === 'string' ? option.description : '',
			})
		}
		result.push({ question: q.question, multiSelect: q.multiSelect === true, options })
	}
	return result
}

export function projectRequests(rows: Record<string, unknown>[], entities: Entity[]): RequestDetail[] {
	const sessions = new Map(
		entities.filter((entity) => entity.kind === 'session').map((session) => [session.id, session]),
	)
	return rows.flatMap((row): RequestDetail[] => {
		const session = typeof row.session_id === 'string' ? sessions.get(row.session_id) : undefined
		if (!session || row.status !== 'pending' || typeof row.id !== 'string') return []
		const tool = typeof row.tool_name === 'string' ? row.tool_name : 'Unknown tool'
		const name = tool.toLowerCase().replace(/_/g, '')
		const decodedInput = toolInput(row.tool_input)
		const input = record(decodedInput)
		const kind = name === 'exitplanmode' ? 'plan' : name === 'askuserquestion' ? 'question' : 'tool'
		return [
			{
				id: row.id,
				sessionId: session.id,
				taskId: session.taskId,
				revision: createHash('sha256').update(JSON.stringify(row)).digest('hex'),
				requestKind: kind,
				name:
					kind === 'plan'
						? 'Plan confirmation'
						: kind === 'question'
							? 'Question from the agent'
							: `Approve ${tool}`,
				details:
					kind === 'plan' && typeof input.plan === 'string'
						? input.plan
						: JSON.stringify(decodedInput ?? null, null, 2),
				questions: kind === 'question' ? questions(input.questions) : [],
			},
		]
	})
}

export function requestEntities(requests: RequestDetail[]): Entity[] {
	return requests.map(({ details: _details, questions: _questions, ...request }) => ({ kind: 'request', ...request }))
}
