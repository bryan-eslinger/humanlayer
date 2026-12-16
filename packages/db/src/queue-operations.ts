import { createHash } from 'node:crypto'

import { and, asc, eq, inArray, sql } from 'drizzle-orm'
import type { PgDatabase } from 'drizzle-orm/pg-core'
import type { PostgresJsQueryResultHKT } from 'drizzle-orm/postgres-js'

import { queueOperations, type QueueOperationResult } from './tables/queue-operations'
import { queuedMessages, type QueuedMessage, type QueuedMessageInsert } from './tables/queued-messages'
import { sessions } from './tables/sessions'

type Transaction = PgDatabase<PostgresJsQueryResultHKT>
export interface QueueScope {
	sessionId: string
	organizationId: string
}
export interface QueueWrite extends QueueScope {
	operationId: string
	changes: Array<
		| { type: 'create'; id: string; content: string }
		| { type: 'update'; id: string; expected: string; content: string }
		| { type: 'delete'; id: string; expected: string }
	>
	order?: { expectedIds: string[]; desiredIds: string[] }
	delivery: { type: 'normal' }
}
const hash = (value: unknown) => createHash('sha256').update(JSON.stringify(value)).digest('hex')

export function messageBaseline(message: QueuedMessage): string {
	return hash([
		message.id,
		message.session_id,
		message.content,
		message.status,
		message.deliver_on_interrupt,
		message.user_id,
		message.author_display_name,
		message.multiplayer_prompting_active,
	])
}

export async function lockQueueSession(tx: Transaction, input: QueueScope) {
	const [session] = await tx
		.select()
		.from(sessions)
		.where(and(eq(sessions.id, input.sessionId), eq(sessions.organization_id, input.organizationId)))
		.for('no key update')
	return session
}

export async function readPendingQueue(tx: Transaction, input: QueueScope) {
	return tx
		.select()
		.from(queuedMessages)
		.where(
			and(
				eq(queuedMessages.organization_id, input.organizationId),
				eq(queuedMessages.session_id, input.sessionId),
				eq(queuedMessages.status, 'pending'),
			),
		)
		.orderBy(asc(queuedMessages.position), asc(queuedMessages.id))
}

export function pendingSnapshot(messages: QueuedMessage[]) {
	return messages.map((message) => ({ id: message.id, content: message.content, baseline: messageBaseline(message) }))
}

export async function enqueue(tx: Transaction, input: QueuedMessageInsert) {
	const scope = { sessionId: input.session_id, organizationId: input.organization_id }
	if (!(await lockQueueSession(tx, scope))) throw new Error('Queue session not found')
	const pending = await readPendingQueue(tx, scope)
	// Resequence rather than overflow the integer after a long-lived queue's many appends.
	if (pending.some((message) => message.position >= 2_147_483_646)) {
		for (const [position, message] of pending.entries()) {
			await tx.update(queuedMessages).set({ position }).where(eq(queuedMessages.id, message.id))
		}
		return tx
			.insert(queuedMessages)
			.values({ ...input, position: pending.length })
			.returning()
	}
	const position = pending.reduce((maximum, message) => Math.max(maximum, message.position), -1) + 1
	return tx
		.insert(queuedMessages)
		.values({ ...input, position })
		.returning()
}

export async function drain(
	tx: Transaction,
	input: QueueScope & {
		mode: 'completion' | 'interrupt'
		batch: boolean
		selectedId?: string
	},
) {
	const session = await lockQueueSession(tx, input)
	if (!session) throw new Error('Queue session not found')
	let pending = (await readPendingQueue(tx, input)).filter(
		(message) => message.resource_owner_user_id === session.resource_owner_user_id,
	)
	if (input.mode === 'interrupt') pending = pending.filter((message) => message.deliver_on_interrupt)
	if (input.selectedId !== undefined) pending = pending.filter((message) => message.id === input.selectedId)
	if (!input.batch) pending = pending.slice(0, 1)
	if (pending.length > 0) {
		await tx
			.update(queuedMessages)
			.set({ status: 'delivered', updated_at: BigInt(Date.now()) })
			.where(
				inArray(
					queuedMessages.id,
					pending.map((message) => message.id),
				),
			)
	}
	return pending
}

export async function lookupQueueOperation(tx: Transaction, input: QueueScope & { operationId: string }) {
	const [record] = await tx
		.select()
		.from(queueOperations)
		.where(
			and(
				eq(queueOperations.id, input.operationId),
				eq(queueOperations.session_id, input.sessionId),
				eq(queueOperations.organization_id, input.organizationId),
			),
		)
	return record?.result ?? null
}

export async function applyWrite(
	tx: Transaction,
	input: QueueWrite,
	actor: {
		userId: string
		authorDisplayName: string | null
		multiplayerPromptingActive: boolean
	},
) {
	const rejected = (reason: string) => ({ kind: 'rejected' as const, reason })
	const session = await lockQueueSession(tx, input)
	if (!session) return rejected('The session is unavailable. Your changes are preserved.')
	// Canonical field construction makes payload identity independent of JSON object-key order.
	const payloadHash = hash([
		input.sessionId,
		input.organizationId,
		input.changes.map((change) =>
			change.type === 'create'
				? [change.type, change.id, change.content]
				: change.type === 'update'
					? [change.type, change.id, change.expected, change.content]
					: [change.type, change.id, change.expected],
		),
		input.order ? [input.order.expectedIds, input.order.desiredIds] : null,
		input.delivery.type,
	])
	const [prior] = await tx.select().from(queueOperations).where(eq(queueOperations.id, input.operationId))
	if (prior) {
		if (
			prior.session_id !== input.sessionId ||
			prior.organization_id !== input.organizationId ||
			prior.payload_hash !== payloadHash
		) {
			return rejected('This operation identity belongs to a different write. Your changes are preserved.')
		}
		return { kind: 'accepted' as const, result: prior.result }
	}
	if (session.archived) return rejected('The session is unavailable. Your changes are preserved.')
	const pending = await readPendingQueue(tx, input)
	const byId = new Map(pending.map((message) => [message.id, message]))
	const changedIds = input.changes.map((change) => change.id)
	if (new Set(changedIds).size !== changedIds.length) return rejected('A message appears in more than one change.')
	for (const change of input.changes) {
		if (change.type === 'create') {
			const [existing] = await tx
				.select({ id: queuedMessages.id })
				.from(queuedMessages)
				.where(eq(queuedMessages.id, change.id))
			if (existing) return rejected('A copied message identity is already in use.')
		} else {
			const message = byId.get(change.id)
			if (!message || messageBaseline(message) !== change.expected)
				return rejected('The queue changed. Compare your changes with the live queue before writing.')
		}
	}
	const deleted = new Set(input.changes.filter((change) => change.type === 'delete').map((change) => change.id))
	const created = input.changes.filter((change) => change.type === 'create')
	const survivingIds = [
		...pending.filter((message) => !deleted.has(message.id)).map((message) => message.id),
		...created.map((change) => change.id),
	]
	if (input.order) {
		if (JSON.stringify(input.order.expectedIds) !== JSON.stringify(pending.map((message) => message.id)))
			return rejected('The queue order changed. Compare the live queue before writing.')
		const desired = input.order.desiredIds
		if (
			desired.length !== survivingIds.length ||
			new Set(desired).size !== desired.length ||
			desired.some((id) => !survivingIds.includes(id))
		)
			return rejected('The queue order must include every surviving and copied message exactly once.')
	}
	for (const change of input.changes) {
		if (change.type === 'create') {
			await enqueue(tx, {
				id: change.id,
				session_id: session.id,
				organization_id: input.organizationId,
				task_id: session.task_id,
				resource_owner_user_id: session.resource_owner_user_id,
				user_id: actor.userId,
				author_display_name: actor.authorDisplayName,
				multiplayer_prompting_active: actor.multiplayerPromptingActive,
				content: change.content,
			})
		} else if (change.type === 'delete') {
			await tx.delete(queuedMessages).where(eq(queuedMessages.id, change.id))
		} else {
			await tx
				.update(queuedMessages)
				.set({ content: change.content, updated_at: BigInt(Date.now()) })
				.where(eq(queuedMessages.id, change.id))
		}
	}
	if (input.order) {
		for (const [position, id] of input.order.desiredIds.entries()) {
			await tx.update(queuedMessages).set({ position }).where(eq(queuedMessages.id, id))
		}
	}
	const result: QueueOperationResult = { changes: 'committed', delivery: { state: 'none' } }
	await tx.insert(queueOperations).values({
		id: input.operationId,
		session_id: input.sessionId,
		organization_id: input.organizationId,
		payload_hash: payloadHash,
		result,
	})
	return { kind: 'accepted' as const, result }
}

export const queuePositionBackfill = sql`WITH ranked AS (
	SELECT id, (row_number() OVER (PARTITION BY session_id ORDER BY created_at, id) - 1)::integer AS position
	FROM queued_messages
) UPDATE queued_messages SET position = ranked.position FROM ranked WHERE queued_messages.id = ranked.id`
