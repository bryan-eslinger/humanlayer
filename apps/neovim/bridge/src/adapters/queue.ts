import type { QueueSource } from '../services/queue.ts'
import { apiClient } from './api.ts'
import type { Config } from './config.ts'

export function queueSource(config: Config, token: () => Promise<string>): QueueSource {
	const client = async () => apiClient(config.apiOrigin, await token())
	return {
		read: async (sessionId, signal) => (await client()).sessions.queuedMessages.read({ sessionId }, { signal }),
		write: async (input) =>
			(await client()).sessions.queuedMessages.write(input, { signal: AbortSignal.timeout(18_000) }),
		operation: async (input) =>
			(await client()).sessions.queuedMessages.operation(input, { signal: AbortSignal.timeout(18_000) }),
	}
}
