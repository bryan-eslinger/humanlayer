import type { TaskSource } from '../services/tasks.ts'
import { apiClient } from './api.ts'
import type { Config } from './config.ts'

export function launchAdapter(
	config: Config,
	token: () => Promise<string>,
): Pick<TaskSource, 'models' | 'project' | 'sources' | 'create' | 'launchDraft'> {
	const client = async () => apiClient(config.apiOrigin, await token())
	return {
		async models(hostId) {
			const { rows } = await (
				await client()
			).sync.onlineHosts(
				{ where: { type: 'comparison', field: ['host_id'], operator: 'eq', value: hostId }, limit: 1000 },
				{ signal: AbortSignal.timeout(15_000) },
			)
			const catalog = rows.find((row) => row.host_id === hostId && row.status === 'online')?.supported_models
			return [catalog?.anthropic, catalog?.codex].flatMap((result) =>
				result?.status === 'ok'
					? result.models
							.filter((model) => !model.hidden)
							.map(({ provider, value, label, effortLevels, supportsAutoMode }) => ({
								provider,
								value,
								label,
								effortLevels,
								supportsAutoMode,
							}))
					: [],
			)
		},
		project: async (projectId, hostId) =>
			(await client()).projects.v2.get({ projectId, hostId }, { signal: AbortSignal.timeout(15_000) }),
		sources: async (projectId, hostId) =>
			(
				await (
					await client()
				).projects.v2.repositorySources.get({ projectId, hostId }, { signal: AbortSignal.timeout(15_000) })
			).sources,
		create: async (input) => (await client()).tasks.v2.create(input, { signal: AbortSignal.timeout(18_000) }),
		launchDraft: async (input) =>
			(await client()).tasks.launchDraft(input, { signal: AbortSignal.timeout(18_000) }),
	}
}
