import {
	contentSearchQuery,
	savedSearchOutput,
	type ContentSearchQuery,
	type EventSearchHit,
	type SavedSearchInput,
	type SavedSearchOutput,
} from '@humanlayer/riptide-api-contract/api/sessions/events/search'
import { literalMatches } from '@humanlayer/riptide-api-contract/lib/content-search'

import type { Snapshots } from '../adapters/snapshots.ts'
import { object, text, ProtocolError, type SemanticEvent } from '../protocol.ts'
import { artifactText } from './artifacts.ts'

export type SearchQuery = ContentSearchQuery
export type Capture = {
	kind: 'artifact' | 'diff'
	taskId: string
	captureId: string
	label: string
	content: string
	side?: 'old' | 'new'
}
export type SearchHit =
	| EventSearchHit
	| {
			target:
				| { kind: 'artifact'; taskId: string; captureId: string; startByte: number; endByte: number }
				| { kind: 'diff'; taskId: string; captureId: string; side: 'old' | 'new'; line: number }
			excerpt: string
			origin: 'captured'
			label: string
	  }
export interface SearchSource {
	saved(input: SavedSearchInput, signal: AbortSignal): Promise<SavedSearchOutput>
	captures(query: SearchQuery, signal: AbortSignal): AsyncGenerator<Capture | { unavailable: string }>
	authorize(taskId: string, signal: AbortSignal): Promise<void>
	sessionTask(sessionId: string, signal: AbortSignal): Promise<{ taskId: string | null } | undefined>
}
export function createSearch(
	source: SearchSource,
	snapshots: () => Snapshots,
	overlay: () => { sessionId: string; event: SemanticEvent }[],
	notify: (event: unknown) => void | Promise<void>,
) {
	const active = new Map<string, { controller: AbortController; generation: number }>()
	function cancel(owner: string) {
		active.get(owner)?.controller.abort()
		active.delete(owner)
	}
	return {
		start(input: unknown) {
			const parsed = contentSearchQuery.safeParse(input)
			if (!parsed.success)
				throw new ProtocolError(-32602, 'Choose a search scope and enter up to 1,024 characters.')
			const query = parsed.data
			cancel(query.owner)
			const controller = new AbortController(),
				signal = controller.signal
			active.set(query.owner, { controller, generation: query.generation })
			let seq = 0
			const emit = async (hits: SearchHit[], coverage: string, detail: string) => {
				if (!signal.aborted)
					await notify({
						owner: query.owner,
						generation: query.generation,
						seq: ++seq,
						hits,
						coverage,
						detail,
					})
			}
			setImmediate(() => {
				void (async () => {
					if (!query.text) {
						await emit([], 'complete', 'Enter literal text to search')
						return
					}
					await emit([], 'loading', 'Searching selected content')
					let partial = false,
						total = 0
					if (query.source === 'conversation') {
						const savedIds = new Set<string>()
						let cursor: string | undefined
						for (let page = 0; page < 200; page++) {
							signal.throwIfAborted()
							const result = savedSearchOutput.parse(
								await source.saved(
									{
										taskId: query.scope === 'task' ? query.taskId : undefined,
										text: query.text,
										caseSensitive: query.caseSensitive,
										cursor,
									},
									signal,
								),
							)
							for (const id of result.persistedIds) savedIds.add(id)
							total += result.hits.length
							partial ||= result.coverage === 'partial'
							await emit(result.hits, 'loading', 'Searching saved conversation pages')
							if (!result.nextCursor) break
							if (result.nextCursor === cursor) throw new Error('Search cursor did not advance')
							cursor = result.nextCursor
							if (page === 199 || total >= 2000) {
								partial = true
								break
							}
						}
						for (const { sessionId, event } of overlay()) {
							signal.throwIfAborted()
							if (event.state !== 'partial' || savedIds.has(event.id)) continue
							if (total >= 2000) {
								partial = true
								break
							}
							const session = await source.sessionTask(sessionId, signal)
							if (!session || (query.scope === 'task' && session.taskId !== query.taskId)) continue
							const field = event.kind === 'toolCall' ? 'inputText' : 'text'
							const content = event.kind === 'toolCall' ? event.inputText : event.text
							if (Buffer.byteLength(content) > 8 * 1024 * 1024) {
								partial = true
								continue
							}
							const result = literalMatches({
								...query,
								content,
								limit: 20,
							})
							total += result.hits.length
							partial ||= result.partial
							await emit(
								result.hits.map((match) => ({
									target: {
										kind: 'event',
										taskId: session.taskId,
										sessionId,
										eventId: event.id,
										field,
										startByte: match.startByte,
										endByte: match.endByte,
									},
									origin: 'live',
									excerpt: match.excerpt,
								})),
								'loading',
								'Includes available live output, not saved history',
							)
						}
					} else {
						for await (const capture of source.captures(query, signal)) {
							signal.throwIfAborted()
							if ('unavailable' in capture) {
								partial = true
								await emit([], 'loading', capture.unavailable)
								continue
							}
							const result = literalMatches({ ...query, content: capture.content, limit: 100 })
							partial ||= result.partial
							total += result.hits.length
							await emit(
								result.hits.map((match) => ({
									target:
										capture.kind === 'artifact'
											? {
													kind: 'artifact',
													taskId: capture.taskId,
													captureId: capture.captureId,
													startByte: match.startByte,
													endByte: match.endByte,
												}
											: {
													kind: 'diff',
													taskId: capture.taskId,
													captureId: capture.captureId,
													side: capture.side ?? 'new',
													line: match.line,
												},
									excerpt: match.excerpt,
									origin: 'captured',
									label: capture.label,
								})),
								'loading',
								'Searching captured text only',
							)
							if (total >= 2000) {
								partial = true
								break
							}
						}
					}
					await emit(
						[],
						partial ? 'partial' : 'complete',
						partial
							? 'Some content or matches were omitted. Narrow your search or reopen unavailable captures.'
							: 'Selected content searched; live output covers only available sessions',
					)
				})()
					.catch(async () => {
						await emit(
							[],
							'unavailable',
							'Could not finish this search. Results may be incomplete; reconnect and search again.',
						)
					})
					.finally(() => {
						if (active.get(query.owner)?.controller === controller) active.delete(query.owner)
					})
			})
			return { generation: query.generation }
		},
		cancel(input: unknown) {
			cancel(text(object(input).owner))
			return null
		},
		clear() {
			for (const owner of active.keys()) cancel(owner)
		},
		async open(input: unknown) {
			const params = object(input),
				taskId = text(params.taskId),
				captureId = text(params.captureId)
			await source.authorize(taskId, AbortSignal.timeout(18000))
			if (params.kind === 'artifact') {
				const capture = await snapshots().restoreArtifact(captureId)
				if (capture.taskId !== taskId) throw new ProtocolError(-32602, 'Could not match the captured artifact')
				const byte = Number(params.startByte),
					bytes = Buffer.from(capture.content)
				if (
					!Number.isInteger(byte) ||
					byte < 0 ||
					byte > bytes.length ||
					(byte < bytes.length && (bytes[byte] & 0xc0) === 0x80)
				)
					throw new ProtocolError(-32602, 'Could not locate captured text')
				const prefixEnd = bytes[byte] === 10 && bytes[byte - 1] === 13 ? byte - 1 : byte
				return {
					...capture,
					content: artifactText(capture.content),
					displayByte: Buffer.byteLength(artifactText(bytes.subarray(0, prefixEnd).toString('utf8'))),
				}
			}
			const capture = await snapshots().restore(captureId)
			if (capture.taskId !== taskId) throw new ProtocolError(-32602, 'Could not match the captured file')
			return snapshots().display(capture, `search:${captureId}`)
		},
	}
}
