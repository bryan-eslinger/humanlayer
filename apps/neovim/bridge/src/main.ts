import { createAuth, cliAuthDeps } from './adapters/auth.ts'
import { configFrom } from './adapters/config.ts'
import { overviewSource } from './adapters/overview.ts'
import { sessionSource } from './adapters/sessions.ts'
import { createHandlers } from './handlers.ts'
import type { OverviewSource } from './services/overview.ts'
import type { SessionSource } from './services/sessions.ts'
import { serve } from './transport.ts'

let source: OverviewSource | undefined
let sessions: SessionSource | undefined
const registry = createHandlers(
	{
		async initialize(input) {
			const config = configFrom(input)
			const auth = createAuth(config, await cliAuthDeps())
			const identity = await auth.initialize()
			source = overviewSource(config, auth.token, identity.accountId)
			sessions = sessionSource(config, auth.token)
			return identity
		},
		source: {
			follow: (signal, publish) => {
				if (!source) throw new Error('Not initialized')
				return source.follow(signal, publish)
			},
		},
		sessions: {
			follow: (...args) => {
				if (!sessions) throw new Error('Not initialized')
				return sessions.follow(...args)
			},
			send: (...args) => {
				if (!sessions) throw new Error('Not initialized')
				return sessions.send(...args)
			},
		},
	},
	(method, params) => server.notify(method, params),
)
const server = serve(process.stdin, process.stdout, registry.handlers, registry.close)
for (const signal of ['SIGTERM', 'SIGINT'] as const) {
	process.on(signal, () => {
		server.stop()
		process.exit(0)
	})
}
