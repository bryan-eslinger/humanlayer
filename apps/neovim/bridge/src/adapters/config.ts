import { object, ProtocolError, text } from '../protocol.ts'

export interface Config {
	environment: 'local' | 'dev' | 'beta' | 'prod'
	apiOrigin: string
	syncOrigin: string
	appOrigin?: string
}

export function configFrom(input: unknown): Config {
	const value = object(input)
	const environment = text(value.environment)
	if (!['local', 'dev', 'beta', 'prod'].includes(environment)) {
		throw new ProtocolError(-32602, 'Choose a CLI environment: local, dev, beta, or prod')
	}
	function origin(input: unknown) {
		let url: URL
		try {
			url = new URL(text(input))
		} catch {
			throw new ProtocolError(-32602, 'Set the API and sync origins for your CLI environment')
		}
		if (
			!['http:', 'https:'].includes(url.protocol) ||
			url.username ||
			url.password ||
			url.search ||
			url.hash ||
			url.pathname !== '/'
		) {
			throw new ProtocolError(-32602, 'Set an HTTP or HTTPS origin without a path or credentials')
		}
		if (url.protocol !== 'https:' && !['localhost', '127.0.0.1', '[::1]'].includes(url.hostname)) {
			throw new ProtocolError(-32602, 'Use HTTPS for a remote HumanLayer endpoint')
		}
		return url.origin
	}
	const config: Config = {
		environment: environment as Config['environment'],
		apiOrigin: origin(value.apiOrigin),
		syncOrigin: origin(value.syncOrigin),
	}
	if (value.appOrigin) config.appOrigin = origin(value.appOrigin)
	return config
}
