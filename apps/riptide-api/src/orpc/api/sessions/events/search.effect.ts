import { conversationEvents } from '@humanlayer/db/tables/conversation-events'
import type { eventSearchHit } from '@humanlayer/riptide-api-contract/api/sessions/events/search'
import { conversationText, literalMatches } from '@humanlayer/riptide-api-contract/lib/content-search'
import { and, asc, eq, gt } from 'drizzle-orm'
import { Effect } from 'effect'
import type z from 'zod/v4'

import { buildConversationEventsSyncWhere } from '../../../../db/sync-auth'
import { mapPostgresErrorToResponse } from '../../../../effects/services/postgres/error-mapping'
import { PostgresDb } from '../../../../effects/services/postgres/postgres-db.service'
import { Sentry } from '../../../../instrument'
import { effectOrpcBaseOrganizationRequired } from '../../../effect-base'

export const searchSessionEventsProcedure = effectOrpcBaseOrganizationRequired.sessions.events.search.effect(
	function* ({ input, context, errors }) {
		return yield* Effect.gen(function* () {
			if (!input.text)
				return { hits: [], persistedIds: [], nextCursor: null, coverage: 'complete' as const, scanned: 0 }
			const postgres = yield* PostgresDb
			const authorization = yield* Effect.try({
				try: () => buildConversationEventsSyncWhere(context.auth, postgres.client),
				catch: () => errors.INTERNAL_SERVER_ERROR({}),
			})
			// Bounded keyset scan: query text never enters SQL or a collation-dependent LIKE.
			const rows = yield* postgres.query(
				postgres.client
					.select()
					.from(conversationEvents)
					.where(
						and(
							authorization,
							input.taskId ? eq(conversationEvents.task_id, input.taskId) : undefined,
							input.sessionId ? eq(conversationEvents.session_id, input.sessionId) : undefined,
							input.cursor ? gt(conversationEvents.id, input.cursor) : undefined,
						),
					)
					.orderBy(asc(conversationEvents.id))
					.limit(input.limit + 1),
			)
			const hits: z.infer<typeof eventSearchHit>[] = []
			let partial = false
			for (const row of rows.slice(0, input.limit)) {
				const field = conversationText(row)
				if (new TextEncoder().encode(field.content).length > 8 * 1024 * 1024) {
					partial = true
					continue
				}
				const result = literalMatches({ ...input, content: field.content, limit: 20 })
				partial ||= result.partial
				for (const match of result.hits)
					hits.push({
						target: {
							kind: 'event',
							taskId: row.task_id,
							sessionId: row.session_id,
							eventId: row.id,
							field: field.field,
							startByte: match.startByte,
							endByte: match.endByte,
						},
						excerpt: match.excerpt,
						origin: 'saved',
					})
			}
			return {
				hits,
				persistedIds: rows.slice(0, input.limit).map((row) => row.id),
				nextCursor: rows.length > input.limit ? (rows[input.limit - 1]?.id ?? null) : null,
				coverage: partial ? ('partial' as const) : ('complete' as const),
				scanned: Math.min(rows.length, input.limit),
			}
		}).pipe(
			Effect.withSpan('sessions.events.search'),
			Effect.tapError(Effect.logError),
			Effect.tapError((error) => Effect.sync(() => Sentry.captureException(error))),
			Effect.catchTags({ PostgresDbQueryError: (error) => mapPostgresErrorToResponse(error, errors) }),
		)
	},
)
