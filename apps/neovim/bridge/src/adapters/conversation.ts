import { conversationText } from '@humanlayer/riptide-api-contract/lib/content-search'

import type { SemanticEvent } from '../protocol.ts'

export type ConversationRow = Record<string, unknown>
const string = (value: unknown) => (typeof value === 'string' ? value : '')

export function projectConversation(rows: ConversationRow[]): SemanticEvent[] {
	const events: SemanticEvent[] = []
	for (const row of rows) {
		if (typeof row.id !== 'string') continue
		const base = {
			id: row.id,
			order: Number(row.created_at) || Date.parse(string(row.created_at)) || 0,
			parentToolUseId: typeof row.parent_tool_use_id === 'string' ? row.parent_tool_use_id : null,
			state: 'persisted' as const,
		}
		switch (row.event_type) {
			case 'message':
				events.push({ ...base, kind: 'message', role: string(row.role), text: string(row.content) })
				break
			case 'thinking':
			case 'system':
				events.push({ ...base, kind: row.event_type, text: string(row.content) })
				break
			case 'tool_call':
				events.push({
					...base,
					kind: 'toolCall',
					toolUseId: string(row.tool_call_id),
					name: string(row.tool_name),
					inputText: conversationText({
						event_type: 'tool_call',
						content: null,
						tool_input_json: row.tool_input_json,
						tool_result_content: null,
					}).content,
				})
				break
			case 'tool_result':
				events.push({
					...base,
					kind: 'toolResult',
					toolUseId: typeof row.tool_result_for_id === 'string' ? row.tool_result_for_id : null,
					text: typeof row.tool_result_content === 'string' ? row.tool_result_content : string(row.content),
				})
		}
	}
	return events.sort((a, b) => a.order - b.order || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0))
}
