import type { OrchestratorSource } from '../services/orchestrator.ts'
import { apiClient } from './api.ts'
import type { Config } from './config.ts'
import { feedbackRecipients } from './feedback.ts'

export function orchestratorSource(
	config: Config,
	token: () => Promise<string>,
	accountId: string,
): OrchestratorSource {
	const client = async () => apiClient(config.apiOrigin, await token())
	const options = () => ({ signal: AbortSignal.timeout(18_000) })
	return {
		async project(projectId) {
			return (await (await client()).projects.v2.get({ projectId }, options())).project
		},
		async session(id) {
			const { rows } = await (
				await client()
			).sync.sessions(
				{ where: { type: 'comparison', field: ['id'], operator: 'eq', value: id }, limit: 1 },
				options(),
			)
			const row = rows.find((row) => row.id === id)
			return row && { id: row.id, taskId: row.task_id, archived: row.archived }
		},
		async task(id) {
			const { rows } = await (
				await client()
			).sync.tasks(
				{ where: { type: 'comparison', field: ['id'], operator: 'eq', value: id }, limit: 1 },
				options(),
			)
			const row = rows.find((row) => row.id === id)
			return row && { id: row.id, projectId: row.project_id, archived: row.archived }
		},
		recipients: feedbackRecipients(config, token, accountId),
	}
}
