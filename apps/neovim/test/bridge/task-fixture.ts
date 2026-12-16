import { projectHost } from '../../bridge/src/services/hosts.ts'
import type { TaskSource } from '../../bridge/src/services/tasks.ts'

export const projectId = '019b0df1-0000-7000-8000-000000000001'
export const repository = {
	remoteUrl: 'https://github.com/example/repo.git',
	repositoryIdentity: 'github.com/example/repo',
	defaultBranch: 'main',
	default: true,
	autoPushBranch: false,
	copyGlobs: [],
	setupCommand: 'bun install',
}
export const launchInput = {
	hostId: 'host-selected',
	name: 'Build a feature',
	prompt: 'Exact prompt\n\n  indentation',
	preset: 'freeform',
	projectId,
	repositoryIdentity: repository.repositoryIdentity,
	agent: 'claude',
	provider: 'anthropic',
	model: 'opus',
	permissionsMode: 'default',
}
export const config = {
	environment: 'local' as const,
	apiOrigin: 'http://localhost:8700',
	syncOrigin: 'http://localhost:8888',
}
export function taskFixture(): TaskSource {
	return {
		models: async () => [
			{
				provider: 'anthropic',
				value: 'opus',
				label: 'Opus',
				effortLevels: ['low', 'medium', 'high', 'max'],
				supportsAutoMode: true,
			},
			{
				provider: 'codex',
				value: 'gpt-5',
				label: 'GPT-5',
				effortLevels: ['low', 'medium', 'high'],
				supportsAutoMode: false,
			},
		],
		hosts: async () => [projectHost({ host_id: 'host-selected', host_name: 'Chosen host', status: 'online' })],
		project: async () => ({
			project: {
				id: projectId,
				organizationId: projectId,
				name: 'Project',
				description: null,
				private: true,
				createdBy: 'user',
				resourceOwnerUserId: 'user',
				repositories: [repository],
				archived: false,
				createdAt: 1,
				updatedAt: 1,
			},
			location: null,
		}),
		sources: async () => ({ [repository.repositoryIdentity]: { kind: 'filesystem', path: '/host/source' } }),
		create: async (input) => ({
			taskId: input.taskId,
			sessionId: input.firstSession.id as string,
			result: 'created',
		}),
		launchDraft: async (input) => ({
			taskId: input.draftId,
			firstSessionId: input.firstSession.id,
			outcome: 'created',
		}),
		task: async (id) => ({ id, name: 'Task', archived: false, owner: 'user' }),
		session: async (id) => ({ id, taskId: 'task', status: 'running', archived: false, creator: 'user' }),
		archived: async () => [],
		rename: async () => ({ success: true }),
		archive: async () => ({ success: true }),
		interrupt: async () => ({ success: true }),
	}
}
