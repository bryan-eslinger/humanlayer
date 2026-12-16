import { sql } from 'drizzle-orm'
import { bigint, index, jsonb, pgTable, text, uniqueIndex, uuid } from 'drizzle-orm/pg-core'

import { organizations } from './organizations'
import { sessions } from './sessions'

export interface QueueOperationResult {
	changes: 'committed'
	delivery: { state: 'none' | 'pending' | 'delivered' | 'failed'; messageId?: string; reason?: string }
}

export const queueOperations = pgTable(
	'queue_operations',
	{
		id: uuid().primaryKey(),
		organization_id: uuid()
			.notNull()
			.references(() => organizations.id, { onDelete: 'cascade' }),
		session_id: uuid()
			.notNull()
			.references(() => sessions.id, { onDelete: 'cascade' }),
		payload_hash: text().notNull(),
		result: jsonb().notNull().$type<QueueOperationResult>(),
		// Keep the identity after queue-row deletion so a committed outcome remains reconcilable.
		selected_message_id: uuid(),
		delivery_state: text().notNull().$type<'none' | 'pending' | 'delivered' | 'failed'>().default('none'),
		created_at: bigint({ mode: 'bigint' })
			.notNull()
			.default(sql`(extract(epoch from now()) * 1000)::bigint`),
	},
	(t) => [
		index('queue_operations_org_session_idx').on(t.organization_id, t.session_id),
		index('queue_operations_session_idx').on(t.session_id),
		uniqueIndex('queue_operations_one_pending_selected_idx')
			.on(t.session_id)
			.where(sql`${t.delivery_state} = 'pending'`),
	],
)
