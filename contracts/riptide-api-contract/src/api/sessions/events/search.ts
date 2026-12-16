import z from 'zod/v4'

import { contractBuilder } from '../../../contract-builder'

export const savedSearchInput = z.object({
	taskId: z.uuidv7().optional(),
	sessionId: z.uuidv7().optional(),
	text: z.string().max(1024),
	caseSensitive: z.boolean(),
	cursor: z.uuidv7().optional(),
	limit: z.number().int().min(1).max(25).default(25),
})
export const eventSearchHit = z.object({
	target: z.object({
		kind: z.literal('event'),
		taskId: z.string().nullable(),
		sessionId: z.string(),
		eventId: z.string(),
		field: z.enum(['text', 'inputText']),
		startByte: z.number().int().nonnegative(),
		endByte: z.number().int().nonnegative(),
	}),
	excerpt: z.string(),
	origin: z.enum(['saved', 'live']).default('saved'),
})
export const savedSearchOutput = z.object({
	persistedIds: z.array(z.string()),
	hits: z.array(eventSearchHit),
	nextCursor: z.string().nullable(),
	coverage: z.enum(['complete', 'partial']),
	scanned: z.number(),
})
export const searchSessionEventsContract = contractBuilder.input(savedSearchInput).output(savedSearchOutput)
export const contentSearchQuery = savedSearchInput
	.omit({ cursor: true, limit: true, sessionId: true })
	.extend({
		owner: z.string().min(1).max(200),
		generation: z.number().int().nonnegative(),
		source: z.enum(['conversation', 'artifacts', 'code']),
		scope: z.enum(['task', 'accessible']),
	})
	.refine((query) => query.scope !== 'task' || query.taskId !== undefined)
export type ContentSearchQuery = z.infer<typeof contentSearchQuery>
export type EventSearchHit = z.infer<typeof eventSearchHit>
export type SavedSearchInput = z.input<typeof savedSearchInput>
export type SavedSearchOutput = z.infer<typeof savedSearchOutput>
