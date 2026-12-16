import type { TaskSource, TaskRecord, SessionRecord } from '../services/tasks.ts'
import { apiClient } from './api.ts'
import type { Config } from './config.ts'
import { hostSource } from './hosts.ts'
import { launchAdapter } from './launch.ts'

export function taskSource(config: Config, token: () => Promise<string>, accountId: string): TaskSource {
	const client = async () => apiClient(config.apiOrigin, await token())
	const options = () => ({ signal: AbortSignal.timeout(18_000) })
	const task = (row: {
		id: string
		name: string
		archived: boolean
		resource_owner_user_id: string
	}): TaskRecord => ({ id: row.id, name: row.name, archived: row.archived, owner: row.resource_owner_user_id })
	return {
		...launchAdapter(config, token),
		async managementSessions(taskId) {
			const result: (SessionRecord & { name: string })[] = []
			for (let offset = 0; ; offset += 1000) {
				const { rows } = await (
					await client()
				).sync.sessions(
					{
						where: { type: 'comparison', field: ['task_id'], operator: 'eq', value: taskId },
						limit: 1000,
						offset,
					},
					options(),
				)
				result.push(
					...rows
						.filter((row) => row.task_id === taskId)
						.map((row) => ({
							id: row.id,
							taskId: row.task_id,
							name: row.title || row.id,
							creator: row.created_by,
							status: row.status,
							archived: row.archived,
						})),
				)
				if (rows.length < 1000) return result
			}
		},
		hosts: () => hostSource(config, token, accountId).list(options().signal),
		async task(id) {
			const { rows } = await (
				await client()
			).sync.tasks(
				{ where: { type: 'comparison', field: ['id'], operator: 'eq', value: id }, limit: 1 },
				options(),
			)
			const row = rows.find((row) => row.id === id)
			return row ? task(row) : undefined
		},
		async session(id): Promise<SessionRecord | undefined> {
			const { rows } = await (
				await client()
			).sync.sessions(
				{ where: { type: 'comparison', field: ['id'], operator: 'eq', value: id }, limit: 1 },
				options(),
			)
			const row = rows.find((row) => row.id === id)
			return row
				? {
						id: row.id,
						taskId: row.task_id,
						creator: row.created_by,
						status: row.status,
						archived: row.archived,
					}
				: undefined
		},
		async archived() {
			const result: TaskRecord[] = []
			for (let offset = 0; ; offset += 1000) {
				const { rows } = await (
					await client()
				).sync.tasks(
					{
						where: {
							type: 'and',
							conditions: [
								{
									type: 'comparison',
									field: ['resource_owner_user_id'],
									operator: 'eq',
									value: accountId,
								},
								{ type: 'comparison', field: ['archived'], operator: 'eq', value: true },
							],
						},
						limit: 1000,
						offset,
					},
					options(),
				)
				result.push(...rows.map(task))
				if (rows.length < 1000) return result
			}
		},
		rename: async (input) => (await client()).tasks.update(input, options()),
		archive: async (input) => (await client()).tasks.archive(input, options()),
		interrupt: async (input) => (await client()).sessions.interrupt(input, options()),
	}
}
