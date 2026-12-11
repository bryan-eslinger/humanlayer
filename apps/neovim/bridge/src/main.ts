import { approvalSource } from './adapters/approvals.ts'
import { createAuth, cliAuthDeps } from './adapters/auth.ts'
import { configFrom } from './adapters/config.ts'
import { overviewSource } from './adapters/overview.ts'
import { sessionSource } from './adapters/sessions.ts'
import { createHandlers } from './handlers.ts'
import type { RequestDetail } from './services/attention.ts'
import type { OverviewSource } from './services/overview.ts'
import type { RequestSource } from './services/requests.ts'
import type { SessionSource } from './services/sessions.ts'
import { serve } from './transport.ts'

let source: OverviewSource | undefined
let sessions: SessionSource | undefined
let requests: RequestSource | undefined
let attention: RequestDetail[] = []
const registry = createHandlers(
	{
		async initialize(input) {
			const config = configFrom(input)
			const auth = createAuth(config, await cliAuthDeps())
			const identity = await auth.initialize()
			attention = []
			source = overviewSource(config, auth.token, identity.accountId, (next) => {
				attention = next
			})
			sessions = sessionSource(config, auth.token)
			requests = approvalSource(config, auth.token, (id) => attention.find((request) => request.id === id))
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
		requests: {
			get: (id) => requests?.get(id),
			resolve: (...args) => {
				if (!requests) throw new Error('Not initialized')
				return requests.resolve(...args)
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
