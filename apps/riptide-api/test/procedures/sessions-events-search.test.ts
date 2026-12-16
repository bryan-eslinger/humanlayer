import { describe, it } from '@effect/vitest'
import { conversationEvents } from '@humanlayer/db/tables/conversation-events'
import { organizations } from '@humanlayer/db/tables/organizations'
import { sessions } from '@humanlayer/db/tables/sessions'
import { taskOrganizationAcl } from '@humanlayer/db/tables/task-organization-acl'
import { taskUserAcl } from '@humanlayer/db/tables/task-user-acl'
import { tasks } from '@humanlayer/db/tables/tasks'
import { call } from '@orpc/server'
import { Effect } from 'effect'
import { uuidv7 } from 'uuidv7'
import { beforeAll, afterAll, expect } from 'vitest'

import { searchSessionEventsProcedure } from '../../src/orpc/api/sessions/events/search.effect'
import { createMockApiAuth, createMockApiContext } from '../mocks'
import { bindProcedureToRuntime, createRuntimeWithTestPostgresLayer } from '../utils/effect-procedure-test-runtime'
import { requireExternalTestServices } from '../utils/external-test-services'
import { createTestDb, type TestDb } from '../utils/test-db'

await requireExternalTestServices()
let fixture: TestDb
let runtime: ReturnType<typeof createRuntimeWithTestPostgresLayer>
let organizationId: string, otherOrganizationId: string
const owner = 'search-owner',
	collaborator = 'search-reader',
	hostId = uuidv7()
beforeAll(async () => {
	fixture = await createTestDb('events_search')
	runtime = createRuntimeWithTestPostgresLayer(fixture.db)
	const rows = await fixture.db
		.insert(organizations)
		.values([
			{ name: 'Search', workos_organization_id: uuidv7() },
			{ name: 'Other search', workos_organization_id: uuidv7() },
		])
		.returning()
	if (!rows[0] || !rows[1]) throw new Error('Missing organizations')
	organizationId = rows[0].id
	otherOrganizationId = rows[1].id
}, 60000)
afterAll(async () => {
	await runtime?.dispose()
	await fixture?.cleanup()
}, 30000)
function context(userId = owner, org = organizationId) {
	return createMockApiContext({
		auth: createMockApiAuth({ userId, organizationId: org }),
		services: { db: fixture.db, dbReadReplica: fixture.db },
	})
}
const sourceText = '\u{1f600} prefix\n\u00c9cho %_\\ needle'
async function seed(org = organizationId, userId = owner) {
	const taskId = uuidv7(),
		sessionId = uuidv7()
	await fixture.db.insert(tasks).values({
		id: taskId,
		organization_id: org,
		resource_owner_user_id: userId,
		created_by: userId,
		name: 'Search fixture',
	})
	await fixture.db.insert(sessions).values({
		id: sessionId,
		task_id: taskId,
		organization_id: org,
		resource_owner_user_id: userId,
		created_by: userId,
		host_id: hostId,
		working_directory: '/tmp',
		status: 'ready_for_input',
	})
	const contents = [
		{ event_type: 'message' as const, content: sourceText },
		{ event_type: 'thinking' as const, content: 'needle thinking' },
		{ event_type: 'tool_call' as const, tool_input_json: { path: 'needle', count: 1 } },
		{ event_type: 'tool_call' as const, tool_input_json: 'literal needle' },
		{ event_type: 'tool_result' as const, tool_result_content: 'needle result' },
		{ event_type: 'tool_result' as const, content: 'needle fallback' },
		{ event_type: 'system' as const, content: 'needle notice' },
	]
	const rows = await fixture.db
		.insert(conversationEvents)
		.values(
			contents.map((value) => ({
				...value,
				task_id: taskId,
				session_id: sessionId,
				organization_id: org,
				resource_owner_user_id: userId,
				role: 'assistant' as const,
				created_at: 1n,
			})),
		)
		.returning()
	return { taskId, sessionId, rows }
}
describe('authorized saved conversation search', () => {
	it.effect(
		'filters owners, collaborators, organization ACLs and other organizations before task/session predicates',
		() =>
			Effect.gen(function* () {
				const privateTask = yield* Effect.promise(() => seed())
				const sharedTask = yield* Effect.promise(() => seed())
				const orgTask = yield* Effect.promise(() => seed())
				const crossOrg = yield* Effect.promise(() => seed(otherOrganizationId, collaborator))
				yield* Effect.promise(() =>
					fixture.db.insert(taskUserAcl).values({
						task_id: sharedTask.taskId,
						organization_id: organizationId,
						resource_owner_user_id: owner,
						subject_user_id: collaborator,
						permission_level: 'read',
						granted_by: owner,
					}),
				)
				yield* Effect.promise(() =>
					fixture.db.insert(taskOrganizationAcl).values({
						task_id: orgTask.taskId,
						organization_id: organizationId,
						resource_owner_user_id: owner,
						permission_level: 'read',
						granted_by: owner,
					}),
				)
				const procedure = bindProcedureToRuntime(searchSessionEventsProcedure, runtime)
				for (const scope of [{ taskId: privateTask.taskId }, { sessionId: privateTask.sessionId }]) {
					const denied = yield* Effect.promise(() =>
						call(
							procedure,
							{ ...scope, text: 'needle', caseSensitive: false },
							{ context: context(collaborator) },
						),
					)
					expect(denied.hits).toEqual([])
					expect(denied.persistedIds).toEqual([])
				}
				const result = yield* Effect.promise(() =>
					call(procedure, { text: 'needle', caseSensitive: true }, { context: context(collaborator) }),
				)
				expect(new Set(result.hits.map((hit) => hit.target.taskId))).toEqual(
					new Set([sharedTask.taskId, orgTask.taskId]),
				)
				const wrongOrg = yield* Effect.promise(() =>
					call(
						procedure,
						{ taskId: crossOrg.taskId, text: 'needle', caseSensitive: false },
						{ context: context(collaborator) },
					),
				)
				expect(wrongOrg.hits).toEqual([])
				const owned = yield* Effect.promise(() =>
					call(
						procedure,
						{ taskId: privateTask.taskId, text: 'needle', caseSensitive: true },
						{ context: context() },
					),
				)
				expect(owned.hits).toHaveLength(7)
			}),
	)
	it.effect('searches every source field literally with UTF-8 multiline ranges and deterministic keyset paging', () =>
		Effect.gen(function* () {
			const fixtureTask = yield* Effect.promise(() => seed())
			const procedure = bindProcedureToRuntime(searchSessionEventsProcedure, runtime)
			const found: string[] = []
			let cursor: string | undefined
			do {
				const result = yield* Effect.promise(() =>
					call(
						procedure,
						{ taskId: fixtureTask.taskId, text: 'needle', caseSensitive: true, limit: 2, cursor },
						{ context: context() },
					),
				)
				for (const hit of result.hits) {
					expect(hit.excerpt.length).toBeLessThanOrEqual(360)
					found.push(hit.target.eventId)
				}
				cursor = result.nextCursor ?? undefined
			} while (cursor)
			expect(found).toEqual(fixtureTask.rows.map((row) => row.id).sort())
			for (const text of ['%_', '\\', 'prefix\n\u00c9cho', '\u00e9CHO']) {
				const result = yield* Effect.promise(() =>
					call(procedure, { taskId: fixtureTask.taskId, text, caseSensitive: false }, { context: context() }),
				)
				expect(result.hits).toHaveLength(1)
				const hit = result.hits[0]
				if (!hit) throw new Error('Missing hit')
				expect(Buffer.from(sourceText).subarray(hit.target.startByte, hit.target.endByte).toString()).toBe(
					text === '\u00e9CHO' ? '\u00c9cho' : text,
				)
			}
			const sensitive = yield* Effect.promise(() =>
				call(
					procedure,
					{ taskId: fixtureTask.taskId, text: '\u00e9cho', caseSensitive: true },
					{ context: context() },
				),
			)
			expect(sensitive.hits).toEqual([])
			const blank = yield* Effect.promise(() =>
				call(procedure, { text: '', caseSensitive: true }, { context: context() }),
			)
			expect(blank.scanned).toBe(0)
		}),
	)
	it.effect('reports bounded omitted matches honestly and keeps reads mutation-free', () =>
		Effect.gen(function* () {
			const scope = yield* Effect.promise(() => seed())
			yield* Effect.promise(() =>
				fixture.db.insert(conversationEvents).values({
					task_id: scope.taskId,
					session_id: scope.sessionId,
					organization_id: organizationId,
					resource_owner_user_id: owner,
					event_type: 'message',
					role: 'user',
					content: 'repeat '.repeat(30),
				}),
			)
			const before = yield* Effect.promise(() => fixture.db.select().from(conversationEvents))
			const result = yield* Effect.promise(() =>
				call(
					bindProcedureToRuntime(searchSessionEventsProcedure, runtime),
					{ taskId: scope.taskId, text: 'repeat', caseSensitive: false },
					{ context: context() },
				),
			)
			expect(result.coverage).toBe('partial')
			expect(result.hits).toHaveLength(20)
			expect(yield* Effect.promise(() => fixture.db.select().from(conversationEvents))).toEqual(before)
		}),
	)
})
