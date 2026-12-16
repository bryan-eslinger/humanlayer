import { describe, it } from '@effect/vitest'
import {
	applyWrite,
	drain,
	enqueue,
	lockQueueSession,
	messageBaseline,
	pendingSnapshot,
	queuePositionBackfill,
	readPendingQueue,
	type QueueWrite,
} from '@humanlayer/db/server/queue-operations'
import { onlineHosts } from '@humanlayer/db/tables/online-hosts'
import { organizations } from '@humanlayer/db/tables/organizations'
import { queueOperations } from '@humanlayer/db/tables/queue-operations'
import { queuedMessages } from '@humanlayer/db/tables/queued-messages'
import { sessions } from '@humanlayer/db/tables/sessions'
import { call } from '@orpc/server'
import { eq, sql } from 'drizzle-orm'
import { Deferred, Effect, Fiber } from 'effect'
import { uuidv7 } from 'uuidv7'
import { beforeAll, afterAll, expect } from 'vitest'

import { makeEffectPostgresDbService } from '../../src/effects/services/postgres/postgres-db.service'
import {
	readQueueProcedure,
	writeQueueProcedure,
	queueOperationProcedure,
} from '../../src/orpc/api/sessions/queued-messages.write.effect'
import { createMockApiAuth, createMockApiContext } from '../mocks'
import { bindProcedureToRuntime, createRuntimeWithTestPostgresLayer } from '../utils/effect-procedure-test-runtime'
import { requireExternalTestServices } from '../utils/external-test-services'
import { createTestDb, type TestDb } from '../utils/test-db'

await requireExternalTestServices()
let fixture: TestDb
let organizationId: string
let runtime: ReturnType<typeof createRuntimeWithTestPostgresLayer>
const userId = 'queue-write-user',
	hostId = uuidv7()
const actor = { userId, authorDisplayName: null, multiplayerPromptingActive: false }
beforeAll(async () => {
	fixture = await createTestDb('queue_write')
	runtime = createRuntimeWithTestPostgresLayer(fixture.db)
	const [organization] = await fixture.db
		.insert(organizations)
		.values({ name: 'Queue tests', workos_organization_id: 'org_queue_write' })
		.returning()
	if (!organization) throw new Error('Missing test organization')
	organizationId = organization.id
	await fixture.db.insert(onlineHosts).values({ host_id: hostId, organization_id: organizationId, user_id: userId })
}, 60000)
afterAll(async () => {
	await runtime?.dispose()
	await fixture?.cleanup()
}, 30000)

async function setup() {
	const sessionId = uuidv7()
	await fixture.db.insert(sessions).values({
		id: sessionId,
		organization_id: organizationId,
		resource_owner_user_id: userId,
		created_by: userId,
		host_id: hostId,
		status: 'running',
		prompt: 'initial',
		working_directory: '/tmp',
	})
	const scope = { sessionId, organizationId }
	for (const content of ['first', 'second'])
		await fixture.db.transaction((tx) =>
			enqueue(tx, {
				id: uuidv7(),
				session_id: sessionId,
				organization_id: organizationId,
				resource_owner_user_id: userId,
				content,
			}),
		)
	const pending = await readPendingQueue(fixture.db, scope)
	const [first, second] = pending
	if (!first || !second) throw new Error('Missing queue fixtures')
	const write: QueueWrite = { ...scope, operationId: uuidv7(), changes: [], delivery: { type: 'normal' } }
	return { scope, first, second, write }
}
const context = (uid = userId) =>
	createMockApiContext({
		auth: createMockApiAuth({ userId: uid, organizationId, workosOrganizationId: 'org_queue_write' }),
		services: { db: fixture.db, dbReadReplica: fixture.db },
	})

describe('normal transactional queue writes', () => {
	it.effect('commits reorder/copy/text atomically, returns identical outcomes, and rejects ID reuse', () =>
		Effect.gen(function* () {
			const { scope, first, second, write } = yield* Effect.promise(setup)
			const copyId = uuidv7()
			write.changes = [
				{ type: 'create', id: copyId, content: 'copy' },
				{ type: 'update', id: first.id, expected: messageBaseline(first), content: 'edited' },
			]
			write.order = { expectedIds: [first.id, second.id], desiredIds: [second.id, copyId, first.id] }
			const procedure = bindProcedureToRuntime(writeQueueProcedure, runtime)
			const accepted = yield* Effect.promise(() => call(procedure, write, { context: context() }))
			expect(accepted.kind).toBe('accepted')
			expect(yield* Effect.promise(() => call(procedure, write, { context: context() }))).toEqual(accepted)
			expect(
				(yield* Effect.promise(() => readPendingQueue(fixture.db, scope))).map((message) => [
					message.id,
					message.content,
					message.position,
				]),
			).toEqual([
				[second.id, 'second', 0],
				[copyId, 'copy', 1],
				[first.id, 'edited', 2],
			])
			const reused = yield* Effect.promise(() =>
				call(procedure, { ...write, changes: [] }, { context: context() }),
			)
			expect(reused.kind).toBe('rejected')
			expect(
				yield* Effect.promise(() =>
					fixture.db.select().from(queueOperations).where(eq(queueOperations.id, write.operationId)),
				),
			).toHaveLength(1)
			const lookup = bindProcedureToRuntime(queueOperationProcedure, runtime)
			expect((yield* Effect.promise(() => call(lookup, write, { context: context() }))).result?.changes).toBe(
				'committed',
			)
			const denied = yield* Effect.promise(() =>
				call(lookup, write, { context: context('outsider') }).then(
					() => false,
					() => true,
				),
			)
			expect(denied).toBe(true)
			const read = bindProcedureToRuntime(readQueueProcedure, runtime)
			expect((yield* Effect.promise(() => call(read, scope, { context: context() }))).messages).toEqual(
				pendingSnapshot(yield* Effect.promise(() => readPendingQueue(fixture.db, scope))),
			)
		}),
	)

	it.effect('rejects every mutation on a stale dependency and validates exact order membership', () =>
		Effect.gen(function* () {
			const { scope, first, second, write } = yield* Effect.promise(setup)
			write.changes = [
				{ type: 'delete', id: first.id, expected: 'stale' },
				{ type: 'update', id: second.id, expected: messageBaseline(second), content: 'must not commit' },
			]
			expect(
				(yield* Effect.promise(() => fixture.db.transaction((tx) => applyWrite(tx, write, actor)))).kind,
			).toBe('rejected')
			expect(
				(yield* Effect.promise(() => readPendingQueue(fixture.db, scope))).map((message) => message.content),
			).toEqual(['first', 'second'])
			write.changes = []
			write.order = { expectedIds: [first.id, second.id], desiredIds: [first.id] }
			expect(
				(yield* Effect.promise(() => fixture.db.transaction((tx) => applyWrite(tx, write, actor)))).kind,
			).toBe('rejected')
			expect(
				yield* Effect.promise(() =>
					fixture.db.select().from(queueOperations).where(eq(queueOperations.id, write.operationId)),
				),
			).toHaveLength(0)
		}),
	)

	for (const competing of ['drain', 'enqueue', 'write', 'reorder', 'duplicate'] as const) {
		it.effect(`serializes real competing ${competing} and write transactions under the session lock`, () =>
			Effect.gen(function* () {
				const { scope, first, second, write } = yield* Effect.promise(setup)
				write.changes = [
					{ type: 'update', id: first.id, expected: messageBaseline(first), content: 'our edit' },
				]
				if (competing === 'reorder')
					write.order = { expectedIds: [first.id, second.id], desiredIds: [second.id, first.id] }
				const postgres = makeEffectPostgresDbService(fixture.db)
				const locked = yield* Deferred.make<void>(),
					release = yield* Deferred.make<void>(),
					attempting = yield* Deferred.make<number>()
				const holder = yield* postgres
					.transaction((tx) =>
						Effect.gen(function* () {
							yield* tx.run(() => lockQueueSession(tx.client, scope))
							if (competing === 'drain')
								yield* tx.run(() => drain(tx.client, { ...scope, mode: 'completion', batch: false }))
							else if (competing === 'enqueue' || competing === 'reorder')
								yield* tx.run(() =>
									enqueue(tx.client, {
										session_id: scope.sessionId,
										organization_id: organizationId,
										resource_owner_user_id: userId,
										content: 'appended',
									}),
								)
							else if (competing === 'duplicate') yield* tx.run(() => applyWrite(tx.client, write, actor))
							else
								yield* tx.run(() =>
									applyWrite(
										tx.client,
										{
											...write,
											operationId: uuidv7(),
											changes: [
												{
													type: 'update',
													id: first.id,
													expected: messageBaseline(first),
													content: 'competitor',
												},
											],
										},
										actor,
									),
								)
							yield* Deferred.succeed(locked, undefined)
							yield* Deferred.await(release)
						}),
					)
					.pipe(Effect.forkChild)
				yield* Deferred.await(locked)
				const contender = yield* postgres
					.transaction((tx) =>
						Effect.gen(function* () {
							const [connection] = yield* tx.run(() =>
								tx.client.execute<{ pid: number }>(sql`select pg_backend_pid() as pid`),
							)
							if (!connection) throw new Error('Missing competing connection')
							yield* Deferred.succeed(attempting, connection.pid)
							return yield* tx.run(() => applyWrite(tx.client, write, actor))
						}),
					)
					.pipe(Effect.forkChild)
				const pid = yield* Deferred.await(attempting)
				yield* Effect.promise(() =>
					fixture.db.execute<{ blockers: number[] }>(sql`select pg_blocking_pids(${pid}) as blockers`),
				).pipe(
					Effect.repeat({ until: (rows) => (rows[0]?.blockers.length ?? 0) > 0 }),
					Effect.timeout('5 seconds'),
				)
				yield* Deferred.succeed(release, undefined)
				yield* Fiber.join(holder)
				const result = yield* Fiber.join(contender)
				expect(result.kind).toBe(competing === 'enqueue' || competing === 'duplicate' ? 'accepted' : 'rejected')
				const pending = yield* Effect.promise(() => readPendingQueue(fixture.db, scope))
				expect(pending.find((message) => message.id === first.id)?.content).toBe(
					competing === 'drain'
						? undefined
						: competing === 'reorder'
							? 'first'
							: competing === 'write'
								? 'competitor'
								: 'our edit',
				)
				expect(pending.some((message) => message.id === second.id)).toBe(true)
				if (competing === 'enqueue')
					expect(pending.map((message) => message.content)).toEqual(['our edit', 'second', 'appended'])
				if (competing === 'duplicate')
					expect(
						yield* Effect.promise(() =>
							fixture.db.select().from(queueOperations).where(eq(queueOperations.id, write.operationId)),
						),
					).toHaveLength(1)
			}),
		)
	}

	it.effect(
		'drains explicit positions rather than timestamps; normal enqueue appends; backfill breaks timestamp ties by ID',
		() =>
			Effect.gen(function* () {
				const { scope, first, second, write } = yield* Effect.promise(setup)
				yield* Effect.promise(() =>
					fixture.db
						.update(queuedMessages)
						.set({ created_at: 1n })
						.where(eq(queuedMessages.session_id, scope.sessionId)),
				)
				yield* Effect.promise(() => fixture.db.execute(queuePositionBackfill))
				expect(
					(yield* Effect.promise(() => readPendingQueue(fixture.db, scope))).map((message) => message.id),
				).toEqual([first.id, second.id].sort())
				write.order = { expectedIds: [first.id, second.id].sort(), desiredIds: [second.id, first.id] }
				expect(
					(yield* Effect.promise(() => fixture.db.transaction((tx) => applyWrite(tx, write, actor)))).kind,
				).toBe('accepted')
				const delivered = yield* Effect.promise(() =>
					fixture.db.transaction((tx) => drain(tx, { ...scope, mode: 'completion', batch: false })),
				)
				expect(delivered.map((message) => message.id)).toEqual([second.id])
				expect(
					(yield* Effect.promise(() => readPendingQueue(fixture.db, scope))).map((message) => message.id),
				).toEqual([first.id])
			}),
	)
})
