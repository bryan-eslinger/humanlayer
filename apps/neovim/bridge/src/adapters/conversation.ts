export type ConversationRow = Record<string, unknown>
export interface ConversationEntity {
	id: string
	kind: 'message' | 'tool' | 'notice'
	order: number
	speaker: string
	text: string
	status?: string
}
export interface ToolDetail {
	input: string
	result: string
	error: string
}

const string = (value: unknown) => (typeof value === 'string' ? value : '')
function input(value: unknown): string {
	if (typeof value === 'string') return value
	return value == null ? '' : JSON.stringify(value, null, 2)
}

export function projectConversation(rows: ConversationRow[]) {
	const results = new Map<string, ConversationRow>()
	for (const row of rows) {
		if (typeof row.tool_result_for_id === 'string') results.set(row.tool_result_for_id, row)
	}
	const entities: ConversationEntity[] = []
	const details = new Map<string, ToolDetail>()
	for (const row of rows) {
		if (typeof row.id !== 'string') continue
		const order = Number(row.created_at) || 0
		if (row.event_type === 'tool_call') {
			const result = results.get(string(row.tool_call_id))
			const output =
				string(result?.tool_result_content) || string(result?.content) || string(row.tool_result_content)
			// Producers do not share a separate error column; preserve reported error output verbatim.
			const error = /(?:error|exception|failed)/i.test(output) ? output : ''
			entities.push({
				id: row.id,
				kind: 'tool',
				order,
				speaker: 'Tool',
				text: string(row.tool_name) || 'Tool',
				status: error
					? 'Reported error'
					: result || row.tool_result_content != null
						? 'Complete'
						: 'Waiting for result',
			})
			details.set(row.id, { input: input(row.tool_input_json), result: output, error })
		} else if (row.event_type === 'tool_result' && results.has(string(row.tool_result_for_id))) {
			// Correlated results are shown only when their tool summary is expanded.
			if (!rows.some((call) => call.tool_call_id === row.tool_result_for_id)) {
				entities.push({
					id: row.id,
					kind: 'notice',
					order,
					speaker: 'Tool result',
					text: 'Result without a captured tool call',
				})
				details.set(row.id, {
					input: '',
					result: string(row.tool_result_content) || string(row.content),
					error: '',
				})
			}
		} else if (row.event_type === 'message') {
			entities.push({
				id: row.id,
				kind: 'message',
				order,
				speaker: row.role === 'user' ? 'You' : row.role === 'assistant' ? 'Agent' : 'Session',
				text: string(row.content),
			})
		} else if (row.event_type === 'system' || row.event_type === 'thinking') {
			entities.push({
				id: row.id,
				kind: 'notice',
				order,
				speaker: row.event_type === 'thinking' ? 'Agent thinking' : 'Session',
				text: string(row.content),
			})
		}
	}
	entities.sort((a, b) => a.order - b.order || a.id.localeCompare(b.id))
	return { entities, details }
}
