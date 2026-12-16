import { randomUUID } from 'node:crypto'

import { queuedMessages } from '@humanlayer/db/tables/queued-messages'
import { afterAll, beforeAll, describe, expect, test } from 'vitest'

import { createElectricTestContext, createTestUser, type ElectricTestContext } from './fixtures'

describe('/v2/queued-messages/metadata', () => {
	let ctx: ElectricTestContext
	beforeAll(async () => {
		ctx = await createElectricTestContext()
	})
	afterAll(async () => {
		await ctx.shutdown()
	})

	test('projects only count metadata and preserves the authenticated organization boundary', async () => {
		const user = createTestUser(`queue_metadata_${randomUUID()}`)
		const other = await ctx.seedOrganization({ name: 'Other queue organization' })
		const ids: string[] = []
		for (const organization of [ctx.defaultOrganization, other]) {
			const session = await ctx.seedSession({
				resource_owner_user_id: user.userId,
				organization_id: organization.id,
				created_by: user.userId,
				status: 'running',
				working_directory: '/tmp',
				host_id: randomUUID(),
			})
			const id = randomUUID()
			await ctx.db.insert(queuedMessages).values({
				id,
				organization_id: organization.id,
				session_id: session.id,
				resource_owner_user_id: user.userId,
				content: 'Private queued body',
			})
			ids.push(id)
		}
		const server = ctx.createProxyServer({ user, organization: ctx.defaultOrganization })
		const response = await fetch(
			`http://localhost:${server.port}/v2/queued-messages/metadata?offset=-1&columns=content`,
		)
		expect(response.status).toBe(200)
		const frames = (await response.json()) as Array<{ value?: Record<string, unknown> }>
		const rows = frames.flatMap((frame) => (frame.value ? [frame.value] : []))
		expect(rows.map((row) => row.id)).toEqual([ids[0]])
		expect(Object.keys(rows[0]!).sort()).toEqual(['id', 'session_id', 'status'])
		expect(JSON.stringify(frames)).not.toContain('Private queued body')
		expect(JSON.stringify(frames)).not.toContain(ids[1])
	})
})
