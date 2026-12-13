import type { TaskSource } from '../services/tasks.ts'
import { apiClient } from './api.ts'
import type { Config } from './config.ts'

export function launchAdapter(
	config: Config,
	token: () => Promise<string>,
): Pick<TaskSource, 'project' | 'sources' | 'create' | 'launchDraft'> {
	const client = async () => apiClient(config.apiOrigin, await token())
	return {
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
