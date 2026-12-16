import { stream } from '@durable-streams/client'
import { StreamEventSchema, type StreamEvent } from '@humanlayer/streams/events'

import { object } from '../protocol.ts'
import { apiClient } from './api.ts'
import type { Config } from './config.ts'

export type LiveSource = (
	sessionId: string,
	signal: AbortSignal,
	receive: (event: StreamEvent) => void,
	ready: () => void,
) => Promise<void>

export function sessionStream(config: Config, token: () => Promise<string>): LiveSource {
	return async (sessionId, signal, receive, ready) => {
		await apiClient(config.apiOrigin, await token()).durableStreams.sessions.getOrHydrate(
			{ sessionIds: [sessionId] },
			{ signal },
		)
		const response = await stream<unknown>({
			url: `${config.syncOrigin}/streams/sessions/${encodeURIComponent(sessionId)}`,
			headers: { Authorization: async () => `Bearer ${await token()}` },
			live: 'sse',
			signal,
			backoffOptions: { initialDelay: 250, maxDelay: 1000, multiplier: 2, maxRetries: 0 },
		})
		try {
			response.subscribeJson((batch) => {
				for (const item of batch.items) {
					const row = object(item),
						headers = object(row.headers)
					// Deletion does not prove that previously seen tokens persisted.
					if (headers.control || headers.operation === 'delete') continue
					if (headers.operation !== 'insert' && headers.operation !== 'update')
						throw new Error('Invalid stream operation')
					const event = StreamEventSchema.parse(row.value)
					if (event.session_id !== sessionId || row.key !== event.id || row.type !== event.type)
						throw new Error('Invalid stream identity')
					receive(event)
				}
			})
			// Establish the replay reader before fetching persisted history.
			ready()
			await response.closed
			if (!signal.aborted) throw new Error('Live reader disconnected')
		} finally {
			response.cancel()
		}
	}
}
