import type { WorkflowSource, WorkflowSession } from '../services/workflow.ts'
import { apiClient } from './api.ts'
import type { Config } from './config.ts'

export function workflowSource(config: Config, token: () => Promise<string>): WorkflowSource {
	const client = async () => apiClient(config.apiOrigin, await token())
	const options = () => ({ signal: AbortSignal.timeout(18_000) })
	return {
		async task(id) {
			const { rows } = await (
				await client()
			).sync.tasks(
				{ where: { type: 'comparison', field: ['id'], operator: 'eq', value: id }, limit: 1 },
				options(),
			)
			const row = rows.find((row) => row.id === id)
			return (
				row && {
					id,
					slug: row.slug,
					workflowType: row.workflow_type,
					worktreeTiming: row.worktree_timing,
					projectId: row.project_id,
					workspaceId: row.workspace_id,
					archived: row.archived,
				}
			)
		},
		async sessions(taskId) {
			const result: WorkflowSession[] = []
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
						.map((row) => {
							const extraction = row.next_step_suggestions?.[0]?.extraction
							return {
								id: row.id,
								taskId,
								archived: row.archived,
								createdAt: Number(row.created_at),
								labels: (row.labels ?? []).map((label) => label.name),
								hostId: row.host_id,
								workingDirectory: row.working_directory,
								suggestion:
									extraction?.type === 'next_step_found' ? extraction.nextStepType : undefined,
							}
						}),
				)
				if (rows.length < 1000) return result
			}
		},
		launch: async (input) => (await (await client()).sessions.launch(input, options())).session.id,
		create: async (input) => (await (await client()).sessions.v2.create(input, options())).sessionId,
	}
}
