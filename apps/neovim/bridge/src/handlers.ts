import { PROTOCOL_VERSION, VERSION, ProtocolError, object, type Identity, type OverviewEvent } from './protocol.ts'
import { createOverview, type OverviewSource } from './services/overview.ts'
import { createSessions, type SessionSource } from './services/sessions.ts'

export interface Backend {
	initialize(input: unknown): Promise<Identity>
	source: OverviewSource
	sessions?: SessionSource
}

export function createHandlers(backend: Backend, notify: (method: string, params: unknown) => void) {
	let ready = false
	const sessions =
		backend.sessions &&
		createSessions(
			backend.sessions,
			(event) => notify('session.event', event),
			(error) => {
				ready = false
				overview.close()
				sessions?.closeAll()
				notify('bridge.disconnected', {
					state: error instanceof ProtocolError && error.code === -32001 ? 'auth-required' : 'offline',
				})
			},
		)
	const overview = createOverview(
		backend.source,
		(event: OverviewEvent) => notify('overview.event', event),
		(error) => {
			ready = false
			overview.close()
			sessions?.closeAll()
			notify('bridge.disconnected', {
				state: error instanceof ProtocolError && error.code === -32001 ? 'auth-required' : 'offline',
			})
		},
	)
	const requireReady = () => {
		if (!ready) throw new ProtocolError(-32001, 'Connect your CLI account before browsing tasks')
	}
	const requireSessions = () => {
		requireReady()
		if (!sessions)
			throw new ProtocolError(-32603, 'Could not open the conversation. Rebuild and restart the bridge.')
		return sessions
	}
	return {
		handlers: {
			'bridge.initialize': async (input: unknown) => {
				const params = object(input)
				if (params.protocolVersion !== PROTOCOL_VERSION) {
					throw new ProtocolError(
						-32002,
						'Plugin and bridge versions do not match. Rebuild the bridge, then restart it.',
					)
				}
				if (typeof params.pluginVersion !== 'string')
					throw new ProtocolError(-32602, 'Could not read the plugin version')
				overview.close()
				sessions?.closeAll()
				ready = false
				try {
					const identity = await backend.initialize(params.config)
					ready = true
					return { state: 'ready', protocolVersion: PROTOCOL_VERSION, bridgeVersion: VERSION, identity }
				} catch (error) {
					if (error instanceof ProtocolError && error.code === -32001) {
						return { state: 'auth-required', protocolVersion: PROTOCOL_VERSION, bridgeVersion: VERSION }
					}
					throw error
				}
			},
			'overview.subscribe': () => {
				requireReady()
				return overview.subscribe()
			},
			'overview.close': () => {
				overview.close()
				return null
			},
			'session.open': (input: unknown) => requireSessions().open(input),
			'session.close': (input: unknown) => requireSessions().close(input),
			'session.toolDetail': (input: unknown) => requireSessions().detail(input),
			'session.sendPrompt': (input: unknown) => requireSessions().sendPrompt(input),
			'bridge.shutdown': () => {
				ready = false
				overview.close()
				sessions?.closeAll()
				return null
			},
		},
		close: () => {
			ready = false
			overview.close()
			sessions?.closeAll()
		},
	}
}
