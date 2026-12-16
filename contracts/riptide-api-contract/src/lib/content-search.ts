// Unicode simple case folding, without normalization or multi-character expansion.
// Match original text rather than a lowercased copy to preserve source offsets.
export function literalMatches(input: { content: string; text: string; caseSensitive: boolean; limit?: number }) {
	const hits: { startByte: number; endByte: number; excerpt: string; line: number }[] = []
	if (!input.text) return { hits, partial: false }
	const pattern = input.text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
	const matcher = new RegExp(pattern, input.caseSensitive ? 'gu' : 'giu')
	let previousIndex = 0,
		bytes = 0,
		line = 1
	for (const match of input.content.matchAll(matcher)) {
		if (hits.length >= (input.limit ?? 100)) return { hits, partial: true }
		const prefix = input.content.slice(previousIndex, match.index)
		bytes += new TextEncoder().encode(prefix).length
		line += prefix.split('\n').length - 1
		const endByte = bytes + new TextEncoder().encode(match[0]).length
		hits.push({
			startByte: bytes,
			endByte,
			line,
			excerpt: Array.from(input.content.slice(Math.max(0, match.index - 60), match.index + match[0].length + 120))
				.slice(0, 180)
				.join(''),
		})
		previousIndex = match.index
	}
	return { hits, partial: false }
}

export function conversationText(row: {
	event_type: string
	content: string | null
	tool_input_json: unknown
	tool_result_content: string | null
}) {
	if (row.event_type === 'tool_call')
		return {
			field: 'inputText' as const,
			content:
				typeof row.tool_input_json === 'string'
					? row.tool_input_json
					: row.tool_input_json == null
						? ''
						: JSON.stringify(row.tool_input_json, null, 2),
		}
	return {
		field: 'text' as const,
		content:
			row.event_type === 'tool_result' ? (row.tool_result_content ?? row.content ?? '') : (row.content ?? ''),
	}
}
