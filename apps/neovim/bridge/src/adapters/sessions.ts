import { setTimeout } from 'node:timers/promises'

import { ProtocolError } from '../protocol.ts'
import type { SessionSource } from '../services/sessions.ts'
import { apiClient } from './api.ts'
import type { Config } from './config.ts'
import { sessionStream } from './session-stream.ts'

export function sessionSource(config: Config, token: () => Promise<string>): SessionSource {
	return {
		live: sessionStream(config, token),
		async follow(sessionId, signal, publish) {
			// The events shape is organization-wide. This API keeps detail scoped to open sessions.
			while (!signal.aborted) {
				const client = apiClient(config.apiOrigin, await token())
				const rows = []
				for (let offset = 0; !signal.aborted; offset += 1000) {
					const page = await client.sessions.events
						.list({ sessionId, limit: 1000, offset }, { signal })
						.catch((error: unknown) => {
							if (
								error &&
								typeof error === 'object' &&
								'status' in error &&
								[401, 403].includes(Number(error.status))
							) {
								throw new ProtocolError(-32001, 'Log in again, then restart the bridge')
							}
							throw error
						})
					rows.push(...page.rows)
					if (page.rows.length < 1000) break
				}
				if (!signal.aborted) publish(rows)
				await setTimeout(1000, undefined, { signal })
			}
		},
		async send(input) {
			const client = apiClient(config.apiOrigin, await token())
			return client.sessions.v2.continue(input, { signal: AbortSignal.timeout(18_000) })
		},
	}
}
